//! Phases -1 / 0 — repo sync.
//!
//! Phase -1 (`z_mirror_or_zip`): copy `server_distribution/` from a
//! Z: drive (dev PC working tree). Falls back to the Phase 0 zip
//! download. The current bat impl is in `sync_from_repo.bat`. v0.1
//! shells out for this; v0.2 leaves it as-is since the Z: detection is
//! already trivial in the bat and not worth a port until Linux needs it.
//!
//! Phase 0 (`github_diff`): native GitHub diff sync — replaces
//! `phase0_sync.ps1` (~280 LoC of PowerShell).
//!
//! Algorithm:
//!   1. Read `.icraft_last_sha` for the local SHA.
//!   2. GET /repos/{o}/{r}/commits/{branch} for remote HEAD.
//!   3. If equal: log "up to date", return.
//!   4. Else GET /compare/{local}...{remote}; if 1..299 files: diff
//!      sync; else fall back to full zip.
//!   5. Diff: per file under `.minecraft/server_distribution/`,
//!      skip excluded dirs, handle `removed`, stage self-update
//!      files as `<file>.new`, write everything else to disk.
//!   6. SHA only written if zero errors -- forces retry on next run
//!      when something failed.
//!   7. Full zip: download branch zip, extract, mirror into install
//!      dir (special-case mods/.index, self-update files, datapacks).

use anyhow::{anyhow, Context, Result};
use std::collections::BTreeMap;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;
// std::process::Command/Stdio dropped along with the bat-shell-out
// path in z_mirror_or_zip; sync now stays in-Rust via ureq.

use crate::config::{ServerConfig, GITHUB_REPO_BRANCH, GITHUB_REPO_NAME, GITHUB_REPO_OWNER, REPO_SERVER_PATH};
use crate::github;

// =============================================================================
// Visible sync status — surfaced as a GUI badge so a fail-open / stale-launch
// can't hide in scrolling log output (the operator complaint: "Cycle doesn't
// sync consistently"). Mirrors run::ServerState; the GUI reads sync_status()
// each frame and colours the badge red on the not-ok states.
// =============================================================================

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SyncStatus {
    /// No sync attempted yet this session.
    Idle,
    /// A sync is in flight (HEAD fetch / diff / download).
    Checking,
    /// Marker already == remote HEAD; on-disk git content current. (The
    /// independent-of-SHA verifies — jar hash + expected-state — still run.)
    Current,
    /// A diff or full-zip sync applied changes and advanced the marker.
    Updated,
    /// GitHub API HEAD fetch failed after retries — proceeding with the files
    /// currently on disk as an explicit, LOUD last resort (NOT silent success).
    ApiUnreachable,
    /// A sync ran but some files failed to write (marker NOT advanced; next run
    /// retries).
    PartialFailure,
    /// The content synced, but the launcher binary on disk is NOT the one the
    /// repo carries at the synced commit — i.e. the running exe is stale and
    /// whatever launcher fix shipped in it is NOT live. See
    /// [`verify_launcher_binary`]. Clears itself once the staged `.new` has
    /// been applied and the launcher relaunched.
    LauncherStale,
}

static SYNC_STATUS: Mutex<SyncStatus> = Mutex::new(SyncStatus::Idle);

/// Current visible sync status (read by the GUI badge).
pub fn sync_status() -> SyncStatus {
    *SYNC_STATUS.lock().unwrap()
}

fn set_sync_status(s: SyncStatus) {
    let mut g = SYNC_STATUS.lock().unwrap();
    if *g != s {
        log::info!("[sync] *** sync status: {:?} -> {:?} ***", *g, s);
        *g = s;
    }
}

/// HEAD-fetch retry schedule for the fail-loud path (item: don't fail open).
/// Sleeps BETWEEN attempts, so N entries = N+1 total tries. Short + bounded:
/// the common transient cause is the unauth 60/hr bucket momentarily drained,
/// which a few seconds' backoff can ride out without stalling a Cycle for long.
const HEAD_FETCH_BACKOFF: &[Duration] =
    &[Duration::from_secs(2), Duration::from_secs(4)];

// TesterLogs is the UP-stream log mirror (servers/clients push their logs here);
// no consumer needs it synced DOWN, and a diff that includes a "server logs
// auto-mirror" commit would otherwise pull hundreds of KB of *.log.gz back onto
// the box each Cycle. Excluding it keeps the diff content-only. (Pairs with the
// stamp-head-sha.yml `**/TesterLogs/**` ignore fix that stops these commits from
// advancing .icraft_head_sha and making the Repo HEAD badge read "behind".)
// Since 2026-10-11 the SERVER's mirror is not in this repo at all (it goes to a
// private repo, see logpush.rs) and the folder was taken off the public tip.
// The exclusion stays: those deletions arrive here as `removed` entries and
// must not be acted on, and client logs still live under TesterLogs.
// `.icraft_log_stage` is the launcher's own staging folder (logpush.rs). No
// pack path should ever be called that; listed so that one that was could
// still not write or delete in it. The same for `gc-logs`, the server's GC log
// (config.rs `GC_LOG_DIR`, since 2026-11-04).
const EXCLUDED_DIRS: &[&str] = &[
    "world",
    "logs",
    "crash-reports",
    "backups",
    "libraries",
    ".cache",
    "TesterLogs",
    crate::logpush::STAGE_DIR,
    crate::config::GC_LOG_DIR,
];
pub(crate) const SELF_UPDATE_FILES: &[&str] = &[
    "iridescentserver.bat",
    "iridescentserver.sh",
    "phase0_sync.ps1",
    // The Rust binary swaps in Phase 0.5 too. We stage these as .new
    // so the next icraft run picks them up.
    "icraft.exe",
    "icraft",
    // GUI variant (added 2026-05-29): the launcher swapped from CLI
    // (icraft.exe) to GUI (icraft-gui.exe) but this list wasn't
    // updated -- mirror_distro was treating the running .exe as a
    // regular file and hitting "being used by another process" on
    // Windows. STAGED_FILES in self_update.rs MUST match this list (a test
    // there holds it). Who renames each one in: self_update::apply_at_start.
    "icraft-gui.exe",
    "icraft-gui",
];

// Per-server identity files, at the server root: who may join, who is an
// operator, who is banned, and the name cache. They belong to the server they
// sit on, never to the pack, so no sync path may write or delete them:
//   - diff sync: an entry for one of them is skipped whatever its status. The
//     commit that takes them OUT of the repo arrives as `removed`, and without
//     this the launcher would delete the live whitelist on its way through.
//   - full-zip overlay: never copied from the zip (a zip of a commit that still
//     tracks them would put `[]` over the live list).
//   - expected-state pass: never listed for deletion or repair.
// Until 2026-10-11 the pack tracked all five as `[]` next to a development
// `server.properties` (`white-list=false`), so a full-zip sync emptied the
// whitelist and switched it off in one step: the public server failed OPEN.
// A fresh server needs none of them; the game writes its own defaults.
// Root files only: `config/aether/sun_altar_whitelist.json` is pack content.
const SERVER_OWNED_FILES: &[&str] =
    &["whitelist.json", "ops.json", "banned-ips.json", "banned-players.json", "usercache.json"];

/// True if `rel` (relative to the server dir) is one of [`SERVER_OWNED_FILES`].
/// Case-insensitive: the box's file system is.
pub(crate) fn is_server_owned(rel: &str) -> bool {
    SERVER_OWNED_FILES.iter().any(|f| rel.eq_ignore_ascii_case(f))
}

// =============================================================================
// Phase -1 — formerly Z: mirror / dev PC source. Now a thin wrapper
// around github_diff so the launcher pulls everything from the
// GitHub remote, not from a network drive that may serve stale data.
// =============================================================================

/// Incremental sync from the GitHub remote.
///
/// Historically this was Phase -1 — a `Z:` drive mirror copy from a
/// dev-box working tree, with a Phase 0 zip fallback if the drive
/// wasn't present. After the Z: dependency was retired, the function
/// briefly hardcoded `force = true` here, which **cleared the local
/// SHA marker on every invocation** and forced a full repo zip
/// download instead of the diff fast-path. That made every
/// `Run (full)` and every `Sync repo` press redownload the entire
/// repo, behaving worse than the bat it replaced.
///
/// Current behavior: `force = false`. Reads `.icraft_last_sha`,
/// hits the GitHub compare API for changed files only, and downloads
/// just those via raw URLs. Matches the incremental semantics of
/// `sync_from_repo.bat`. The "force a full pull" path is reachable
/// via the GUI's `Sync (--force)` button or `icraft sync --force`,
/// both of which call `github_diff(cfg, true)` directly.
///
/// Function name + signature kept stable so the GUI's `Sync repo`
/// button, the CLI's `sync` subcommand, and `serve()`'s phase -1
/// step keep working without churn.
pub fn z_mirror_or_zip(cfg: &ServerConfig) -> Result<()> {
    log::info!("[sync] incremental sync (origin/main, GitHub compare API)");
    github_diff(cfg, false)
}

// =============================================================================
// Phase 0 — native GitHub diff sync
// =============================================================================

pub fn github_diff(cfg: &ServerConfig, force: bool) -> Result<()> {
    set_sync_status(SyncStatus::Checking);
    if force {
        let sha_file = cfg.last_sha();
        if sha_file.exists() {
            fs::remove_file(&sha_file).ok();
            log::info!("[sync] --force: cleared {}", sha_file.display());
        }
    }

    let local_sha = read_local_sha(&cfg.last_sha());

    // Remote HEAD. A failure here used to immediately `return Ok(())` —
    // fail-OPEN: the server launched on whatever stale files were on disk with
    // no visible signal, and the badge could even keep claiming "(in sync)"
    // against a marker that no longer matched origin. That is exactly the
    // inconsistency the operator hit.
    //
    // Don't fail open silently. RETRY with a short backoff first (the
    // resolve_head_sha helper already does API -> CDN-stamp fallback, and the
    // API client already retries unauthenticated on a revoked-token 401/403;
    // this outer loop rides out a momentarily-drained bucket). Only after the
    // retries are exhausted do we proceed-stale — and then LOUDLY, with a
    // visible ApiUnreachable badge state, not a silent Ok. Setting
    // GITHUB_TOKEN lifts the limit to 5000/hr and is the durable fix.
    let remote_sha = match head_sha_with_retry() {
        Ok(s) => s,
        Err(e) => {
            set_sync_status(SyncStatus::ApiUnreachable);
            log::error!("[sync] !!! GitHub HEAD fetch FAILED after retries: {e:#}");
            log::error!("[sync] !!! PROCEEDING STALE (last resort) -- server will start with the files currently on disk.");
            log::error!("[sync] !!! These may NOT match origin/main. The 'Repo HEAD' badge is now unverifiable.");
            log::error!("[sync] !!! Most common cause: GitHub unauth rate limit (60/hr per IP).");
            log::error!("[sync] !!! FIX: save a GitHub PAT in the launcher (GitHub auth -> Token -> Save) -- it now");
            log::error!("[sync] !!!      authenticates the SYNC too (5000/hr), not just pushes. Or set GITHUB_TOKEN.");
            log::error!("[sync] !!!      Then Cycle again.");
            // The jars can still be checked: raw downloads at the marker's
            // commit do not go through the API, and nothing is fetched unless
            // one is missing or drifted.
            if let Some(local) = local_sha.as_deref().filter(|s| s.len() == 40) {
                verify_custom_jars(cfg, local);
            }
            // Soft-return so serve()'s later phases (jar hash-verify,
            // expected-state) still run against on-disk state; the badge +
            // error banner carry the warning.
            return Ok(());
        }
    };

    if local_sha.as_deref() == Some(remote_sha.as_str()) {
        log::info!("[sync] up to date (commit {})", short_sha(&remote_sha));
        set_sync_status(SyncStatus::Current);
        // Item 1a: the custom-jar manifest verify drifts INDEPENDENTLY of the
        // git SHA (a rebuilt same-filename jar that didn't deploy), so run it
        // even on the marker short-circuit — repairing in place before launch
        // instead of blind-trusting "up to date".
        verify_custom_jars(cfg, &remote_sha);
        // Same argument for the launcher binary, and the short-circuit is
        // exactly where a stale exe used to hide forever.
        verify_launcher_binary(cfg, &remote_sha);
        return Ok(());
    }

    // Decide: diff vs full zip.
    let diff_result = local_sha.as_ref().and_then(|local| {
        if local.len() != 40 { return None; }   // not a real SHA
        match github::compare(GITHUB_REPO_OWNER, GITHUB_REPO_NAME, local, &remote_sha) {
            Ok(cmp) => Some(cmp),
            Err(e) => {
                log::warn!("[sync] compare API failed ({e:#}) — falling back to full zip");
                None
            }
        }
    });

    // Refuse a BACKWARDS move. The sync now reads HEAD from the API while the
    // degraded fallback still reads the (structurally lagging) CDN stamp, so a
    // rate-limited run can resolve a commit that is an ANCESTOR of the marker
    // we already deployed. `status: "behind"` is GitHub saying exactly that.
    // Acting on it would rewind the marker and, because a three-dot compare
    // reports no files in that direction, do it via a pointless full-zip
    // download. Hold what we have and verify against it, not against the older
    // reading -- verifying against the ancestor would "repair" the launcher
    // binary DOWNWARD to the stale exe, which is the very bug being fixed.
    if let Some(cmp) = diff_result.as_ref() {
        if cmp.status == "behind" || cmp.status == "identical" {
            let held = local_sha.clone().unwrap_or_else(|| remote_sha.clone());
            log::warn!(
                "[sync] resolved HEAD {} is BEHIND the deployed marker {} -- NOT rewinding. \
                 This means the HEAD read degraded to the lagging CDN stamp; content stays at the marker.",
                short_sha(&remote_sha), short_sha(&held)
            );
            set_sync_status(SyncStatus::Current);
            verify_custom_jars(cfg, &held);
            verify_launcher_binary(cfg, &held);
            return Ok(());
        }
    }

    let use_diff = match &diff_result {
        Some(cmp) if !cmp.files.is_empty() && cmp.files.len() < github::COMPARE_FILES_CAP => true,
        Some(cmp) if cmp.files.len() >= github::COMPARE_FILES_CAP => {
            log::warn!(
                "[sync] {} files changed (API cap = {}, response truncated) — full zip fallback",
                cmp.files.len(), github::COMPARE_FILES_CAP
            );
            false
        }
        Some(_) => {
            log::warn!("[sync] compare returned no files — full zip fallback");
            false
        }
        None => false,
    };

    let result = if use_diff {
        let cmp = diff_result.unwrap();
        diff_sync(cfg, &cmp.files, &remote_sha, &local_sha)
    } else {
        if local_sha.is_none() {
            log::info!("[sync] first run — downloading full repository zip");
        }
        full_zip_sync(cfg, &remote_sha)
    };
    // Item 1a: verify customs against the manifest after the content sync too —
    // catches out-of-band drift the commit-diff wouldn't have re-listed.
    verify_custom_jars(cfg, &remote_sha);
    verify_launcher_binary(cfg, &remote_sha);
    result
}

/// Verify deployed custom jars against `custom_jars_manifest.json` and RE-FETCH,
/// IN PLACE, any that are content-drifted from the manifest's SHA-256, or that
/// this server's mod index names and that are not there — pulling the
/// canonical bytes from GitHub raw @ `remote_sha`.
///
/// This is the heart of the "manifest-aware custom-jar check that runs even when
/// the marker == HEAD" (item 1a). The registry-desync bug is a rebuilt
/// SAME-FILENAME jar whose content drifted (e.g.
/// `iridescent_tetra_expansion-1.0.0.jar` gaining new item registrations while
/// keeping its `1.0.0` string). github_diff's marker short-circuit never noticed
/// it — the SHA matched, so it returned. Now we hash every deployed manifest jar
/// each sync and repair drift BEFORE the server launches, so one Cycle brings a
/// drifted install fully current (the verify-server.ps1 "STALE" finding).
///
/// A manifest jar that is ABSENT is fetched only when the server's own mod index
/// has it: the manifest is a 3-distro SUPERSET that also lists client-only jars
/// (`mek_walkable_cables`), which are rightly not on a server.
/// Soft-fails per jar (logs), and a failure changes nothing on disk: the
/// drifted jar stays, `mods::cleanup_stale_jars` reports it, and the next start
/// tries again (this runs on every sync, whatever the marker says).
fn verify_custom_jars(cfg: &ServerConfig, remote_sha: &str) {
    verify_custom_jars_with(cfg, remote_sha, &|path| {
        github::fetch_raw(GITHUB_REPO_OWNER, GITHUB_REPO_NAME, remote_sha, path)
    })
}

fn verify_custom_jars_with(cfg: &ServerConfig, remote_sha: &str, fetch: &dyn Fn(&str) -> Result<Vec<u8>>) {
    let manifest = crate::mods::load_custom_jar_hashes(&cfg.custom_jars_manifest());
    if manifest.is_empty() {
        return;
    }
    let mods_dir = cfg.mods_dir();
    let indexed: std::collections::HashSet<String> =
        crate::mods::required_mods(cfg).into_iter().map(|m| m.filename).collect();
    let prefix = REPO_SERVER_PATH.trim_end_matches('/');
    let mut ok = 0usize;
    let mut repaired = 0usize;
    let mut failed = 0usize;

    for (name, expected) in &manifest {
        let target = mods_dir.join(name);
        let present = target.exists();
        if present {
            match sha256_file(&target) {
                Ok(h) if &h == expected => {
                    ok += 1;
                    continue;
                }
                Ok(_) => { /* drifted -> repair below */ }
                Err(e) => {
                    log::warn!("[sync] custom-jar verify: can't hash {name}: {e} (skipping)");
                    continue;
                }
            }
        } else if !indexed.contains(name) {
            continue; // a client-only entry of the superset
        }

        let repo_path = format!("{prefix}/mods/{name}");
        log::warn!(
            "[sync] custom jar {name}: {} -- fetching it @ {}",
            if present { "content drift vs manifest" } else { "MISSING from mods/" },
            short_sha(remote_sha)
        );
        match fetch(&repo_path) {
            Ok(body) => {
                // Guard: only commit bytes that actually match the manifest, so
                // a truncated/wrong response can't swap one bad jar for another.
                let got = sha256_bytes(&body);
                if &got != expected {
                    failed += 1;
                    log::error!(
                        "[sync] custom jar {name}: re-fetched bytes ({}..) still != manifest ({}..) -- left as-is",
                        &got[..got.len().min(16)], &expected[..expected.len().min(16)]
                    );
                    continue;
                }
                // NEVER delete-then-write: a write that failed after the delete
                // would leave the server without the mod.
                match write_whole(&target, &body) {
                    Ok(()) => {
                        repaired += 1;
                        log::info!("[sync] custom jar {name}: repaired in place ({} bytes)", body.len());
                    }
                    Err(e) => {
                        failed += 1;
                        log::error!("[sync] custom jar {name}: could not be written: {e} (what was on disk is still there)");
                    }
                }
            }
            Err(e) => {
                failed += 1;
                log::error!(
                    "[sync] custom jar {name}: re-fetch failed: {e:#} (what was on disk is still there; the next start tries again)"
                );
            }
        }
    }

    if repaired > 0 || failed > 0 {
        log::info!("[sync] custom-jar verify: ok={ok} repaired={repaired} failed={failed}");
    } else {
        log::debug!("[sync] custom-jar verify: all {ok} present jar(s) match manifest");
    }
}

/// The launcher binary CI publishes, and the sidecar carrying its SHA-256.
/// `build-icraft-gui.yml` writes both in the same commit.
const LAUNCHER_EXE: &str = "icraft-gui.exe";
const LAUNCHER_EXE_SHA_FILE: &str = "icraft-gui.exe.sha256";

/// Post-sync assertion: is the launcher binary on disk actually the one the
/// repo carries at the commit we just synced to?
///
/// Why this is separate from "did the sync work". The sync can complete
/// perfectly and still leave a stale launcher, because the exe is a
/// SELF_UPDATE_FILE: it is staged as `icraft-gui.exe.new` and only swapped in
/// on the next launcher restart. Every way that swap can be skipped — a locked
/// file, a Cycle that never relaunched, a proceed-stale run, or (the 09-11 and
/// 09-23 occurrences) a HEAD reading that predated the CI rebuild — ends with
/// the server running on old launcher code and NOTHING saying so. The feature
/// just quietly isn't there; the nightly-restart watcher was dead for three
/// nights that way.
///
/// So we check it explicitly and fail LOUD: red `Sync: LAUNCHER STALE` badge
/// plus `!!!` log lines, and we stage the canonical bytes so the next restart
/// repairs it. Mirrors [`verify_custom_jars`]: manifest-style hash compare,
/// tmp-then-rename, soft-fail throughout (never aborts a sync).
///
/// Comparison is against `remote_sha` — the commit we synced to — so this
/// catches a failed/skipped swap, not a stale HEAD reading. Stale HEAD is
/// `github::resolve_head_sha`'s job; when it does have to degrade to the CDN
/// stamp it says so loudly, and this check is then relative to that same
/// commit. Both ends of the defect are covered, neither silently.
fn verify_launcher_binary(cfg: &ServerConfig, remote_sha: &str) {
    // Bound to locals so the log/format sites read uniformly.
    let (exe_name, sha_name) = (LAUNCHER_EXE, LAUNCHER_EXE_SHA_FILE);
    let exe = cfg.server_dir.join(exe_name);
    if !exe.exists() {
        return; // CLI-only or non-Windows install: nothing to compare against.
    }
    let prefix = REPO_SERVER_PATH.trim_end_matches('/');

    // The sidecar is 64 bytes off the raw CDN at an immutable commit SHA — no
    // API quota, no 12 MB download just to learn whether we're current.
    let sidecar = format!("{prefix}/{sha_name}");
    let expected = match github::fetch_raw(GITHUB_REPO_OWNER, GITHUB_REPO_NAME, remote_sha, &sidecar) {
        Ok(body) => {
            // trim_start_matches the BOM explicitly: U+FEFF is not whitespace,
            // so trim() leaves it and the 64-hex check would reject a
            // perfectly good sidecar written by a BOM-happy editor.
            let s = String::from_utf8_lossy(&body)
                .trim()
                .trim_start_matches('\u{feff}')
                .trim()
                .to_lowercase();
            if s.len() == 64 && s.chars().all(|c| c.is_ascii_hexdigit()) {
                s
            } else {
                log::warn!("[sync] launcher verify: {sha_name} at {} is malformed -- skipping", short_sha(remote_sha));
                return;
            }
        }
        Err(e) => {
            // Absent on any commit older than the sidecar's introduction, and
            // on a transient CDN failure. Neither is worth alarming about.
            log::debug!("[sync] launcher verify: no {sha_name} at {} ({e:#}) -- skipping", short_sha(remote_sha));
            return;
        }
    };

    // A staged .new matching the repo means this Cycle already did its job;
    // self_update applies it on the restart that follows.
    let staged = cfg.server_dir.join(format!("{exe_name}.new"));
    if staged.exists() {
        if matches!(sha256_file(&staged), Ok(h) if h == expected) {
            log::info!(
                "[sync] launcher update staged ({exe_name}.new @ {}) -- applies on the next launcher restart",
                short_sha(remote_sha)
            );
            return;
        }
    }

    let live = match sha256_file(&exe) {
        Ok(h) => h,
        Err(e) => {
            log::warn!("[sync] launcher verify: can't hash {}: {e} (skipping)", exe.display());
            return;
        }
    };
    if live == expected {
        log::debug!("[sync] launcher binary matches origin @ {}", short_sha(remote_sha));
        return;
    }

    // Non-standard layout: the GUI can be launched from outside the install
    // dir (self_update calls these the `here` and `there` copies). If the
    // binary actually RUNNING is the repo's, nothing is stale — don't paint a
    // red badge over a spare copy sitting in server_dir.
    if let Ok(running) = std::env::current_exe() {
        if running != exe && matches!(sha256_file(&running), Ok(h) if h == expected) {
            log::debug!(
                "[sync] launcher verify: running binary {} matches origin @ {} ({} is a stale spare copy)",
                running.display(), short_sha(remote_sha), exe.display()
            );
            return;
        }
    }

    set_sync_status(SyncStatus::LauncherStale);
    let size = fs::metadata(&exe).map(|m| m.len()).unwrap_or(0);
    log::error!("[sync] !!! LAUNCHER STALE: {exe_name} on disk is NOT the binary origin carries at {}.", short_sha(remote_sha));
    log::error!("[sync] !!!   on disk: sha256 {}.. ({size} bytes)", &live[..16]);
    log::error!("[sync] !!!   origin:  sha256 {}..", &expected[..16]);
    log::error!("[sync] !!! Any launcher-side fix in that commit is NOT running. Staging the correct binary now;");
    log::error!("[sync] !!! it applies on the next launcher restart (Cycle relaunches automatically).");

    let repo_path = format!("{prefix}/{exe_name}");
    match github::fetch_raw(GITHUB_REPO_OWNER, GITHUB_REPO_NAME, remote_sha, &repo_path) {
        Ok(body) => {
            let got = sha256_bytes(&body);
            if got != expected {
                log::error!(
                    "[sync] !!! staging ABORTED: fetched {exe_name} hashes {}.. , not the expected {}.. -- left as-is",
                    &got[..16], &expected[..16]
                );
                return;
            }
            // tmp-then-rename, same reasoning as the custom-jar repair: a
            // failed write must never leave a truncated .new for
            // self_update to swap onto the live exe.
            let tmp = staged.with_file_name(format!("{exe_name}.new.icrafttmp"));
            let _ = fs::remove_file(&tmp);
            if let Err(e) = fs::write(&tmp, &body) {
                log::error!("[sync] !!! staging failed (write): {e}");
                let _ = fs::remove_file(&tmp);
                return;
            }
            let _ = fs::remove_file(&staged);
            match fs::rename(&tmp, &staged) {
                Ok(()) => log::warn!(
                    "[sync] staged {} ({} bytes) -- RESTART THE LAUNCHER to apply it",
                    staged.display(), body.len()
                ),
                Err(e) => {
                    let _ = fs::remove_file(&tmp);
                    log::error!("[sync] !!! staging failed (rename): {e}");
                }
            }
        }
        Err(e) => log::error!("[sync] !!! staging failed (download): {e:#}"),
    }
}

/// Fetch remote HEAD with a bounded backoff (see [`HEAD_FETCH_BACKOFF`]).
///
/// AUTHORITATIVE freshness, deliberately: this SHA decides which commit every
/// file is fetched at and is what lands in `.icraft_last_sha`. Reading it from
/// the `.icraft_head_sha` CDN stamp (the pre-2026-09-24 behavior) pinned the
/// sync to a commit that is stale by construction whenever CI has rebuilt
/// `icraft-gui.exe` — the new plain files arrived with the PREVIOUS launcher
/// binary, and the marker then matched, so the next Cycle short-circuited
/// "up to date" on the wrong exe. See `github::resolve_head_sha` for the full
/// mechanism and the request-budget accounting.
///
/// `resolve_head_sha` still degrades to the stamp (loudly) if the API is
/// unusable, and retries a revoked token anonymously; this outer loop rides out
/// a transient rate-limit/offline blip so a single hiccup doesn't drop the
/// whole Cycle to proceed-stale. Cost is 1 API request per Cycle, not per
/// attempt: a drained bucket resolves on the first attempt's stamp fallback.
fn head_sha_with_retry() -> Result<String> {
    let mut last_err = None;
    for attempt in 0..=HEAD_FETCH_BACKOFF.len() {
        match github::resolve_head_sha(
            GITHUB_REPO_OWNER,
            GITHUB_REPO_NAME,
            GITHUB_REPO_BRANCH,
            github::HeadFreshness::Authoritative,
        ) {
            Ok(s) => return Ok(s),
            Err(e) => {
                if let Some(delay) = HEAD_FETCH_BACKOFF.get(attempt) {
                    log::warn!(
                        "[sync] HEAD fetch attempt {} failed ({e:#}); retrying in {}s...",
                        attempt + 1, delay.as_secs()
                    );
                    std::thread::sleep(*delay);
                }
                last_err = Some(e);
            }
        }
    }
    Err(last_err.unwrap_or_else(|| anyhow!("HEAD fetch failed (no error captured)")))
}

// =============================================================================
// Phase 0 — diff fast path
// =============================================================================

fn diff_sync(
    cfg: &ServerConfig,
    files: &[github::ChangedFile],
    remote_sha: &str,
    local_sha: &Option<String>,
) -> Result<()> {
    diff_sync_with(cfg, files, remote_sha, local_sha, &|path| {
        github::fetch_raw(GITHUB_REPO_OWNER, GITHUB_REPO_NAME, remote_sha, path)
    })
}

/// [`diff_sync`] with the download of one repo file passed in, so a test can
/// run it without the network.
fn diff_sync_with(
    cfg: &ServerConfig,
    files: &[github::ChangedFile],
    remote_sha: &str,
    local_sha: &Option<String>,
    fetch: &dyn Fn(&str) -> Result<Vec<u8>>,
) -> Result<()> {
    log::info!(
        "[sync] new commit {} (was {}) -- {} file(s) changed",
        short_sha(remote_sha),
        local_sha.as_deref().map(short_sha).unwrap_or_else(|| "(none)".to_string()),
        files.len()
    );

    let prefix = REPO_SERVER_PATH.trim_end_matches('/');
    let mut synced = 0usize;
    let mut removed = 0usize;
    let mut staged = 0usize;
    let mut skipped = 0usize;
    let mut errors = 0usize;
    // New paths this sync could not write. A renamed file's old copy is then
    // the only one there is, and it stays until the retry has the new one.
    let mut failed: Vec<&str> = Vec::new();

    for f in files {
        let Some(rel) = f.filename.strip_prefix(&format!("{prefix}/")) else {
            skipped += 1; continue;
        };
        if is_excluded(rel) { skipped += 1; continue; }
        if is_server_owned(rel) {
            log::info!("[sync]   [kept] {} is this server's own: the pack's change to it ({}) is not applied", rel, f.status);
            skipped += 1;
            continue;
        }

        let target = cfg.server_dir.join(rel);

        if f.status == "removed" {
            // `A.js` removed and `a.js` added is one file on Windows: deleting
            // the first would take the second with it.
            if current_in(files, &f.filename) {
                skipped += 1;
                continue;
            }
            match remove_synced_file(&cfg.server_dir, rel) {
                Ok(true) => {
                    removed += 1;
                    log::debug!("[sync]   [removed] {}", rel);
                }
                Ok(false) => {}
                Err(e) => {
                    log::warn!("[sync]   [FAIL] remove {}: {}", rel, e);
                    errors += 1;
                }
            }
            continue;
        }

        // Self-update files: stage as <target>.new so the running .bat /
        // exe doesn't get overwritten while in use.
        let dest = if SELF_UPDATE_FILES.iter().any(|s| s == &rel) {
            log::info!("[sync]   [staged] {}", rel);
            staged += 1;
            target.with_file_name(format!(
                "{}.new",
                target.file_name().unwrap_or_default().to_string_lossy()
            ))
        } else {
            target
        };

        if let Err(e) = ensure_parent(&dest) {
            log::warn!("[sync]   [FAIL] mkdir for {}: {}", rel, e);
            errors += 1;
            failed.push(&f.filename);
            continue;
        }
        match fetch(&f.filename) {
            Ok(body) => {
                if let Err(e) = write_whole(&dest, &checkout_line_endings(rel, body)) {
                    log::warn!("[sync]   [FAIL] write {}: {}", rel, e);
                    errors += 1;
                    failed.push(&f.filename);
                } else if !SELF_UPDATE_FILES.iter().any(|s| s == &rel) {
                    synced += 1;
                    log::debug!("[sync]   [synced] {}", rel);
                }
            }
            Err(e) => {
                log::warn!("[sync]   [FAIL] download {}: {:#}", rel, e);
                errors += 1;
                failed.push(&f.filename);
            }
        }
    }

    // A renamed file's old path (audit 2026-12-28, D2). The compare API
    // lists a rename once, under its new name, so without this the old copy
    // stayed on disk for good: a script that moved ran twice. After the loop,
    // so that nothing goes before its replacement is on disk.
    for f in files.iter().filter(|f| f.status == "renamed") {
        let Some(old) = f.previous_filename.as_deref() else { continue };
        let Some(rel) = old.strip_prefix(&format!("{prefix}/")) else { continue };
        if is_excluded(rel) || is_server_owned(rel) || current_in(files, old) {
            continue;
        }
        if failed.contains(&f.filename.as_str()) {
            log::warn!("[sync]   {} is kept: its new copy {} could not be written", rel, f.filename);
            continue;
        }
        match remove_synced_file(&cfg.server_dir, rel) {
            Ok(true) => {
                removed += 1;
                log::info!("[sync]   [renamed] {} -> {}: the old copy is deleted", rel, f.filename.strip_prefix(&format!("{prefix}/")).unwrap_or(&f.filename));
            }
            Ok(false) => {}
            Err(e) => {
                log::warn!("[sync]   [FAIL] remove {} (renamed): {}", rel, e);
                errors += 1;
            }
        }
    }

    // Match phase0_sync.ps1: only write SHA when ALL files succeeded.
    // A partial sync that updates the SHA leaves the install in a
    // half-applied state with no way to retry.
    if errors == 0 {
        write_sha(&cfg.last_sha(), remote_sha)?;
        set_sync_status(SyncStatus::Updated);
    } else {
        set_sync_status(SyncStatus::PartialFailure);
        log::warn!(
            "[sync] {} file(s) failed -- NOT writing SHA marker, next run will retry",
            errors
        );
    }

    log::info!(
        "[sync] done: synced={}, removed={}, staged={}, skipped={}, errors={}",
        synced, removed, staged, skipped, errors
    );
    Ok(())
}

/// Does the compared commit have a file at `path`, going by its change list?
/// Then `path` is not one to delete, whatever another entry says. On a file
/// system that ignores case, a path that differs in case only is the same file.
fn current_in(files: &[github::ChangedFile], path: &str) -> bool {
    files.iter().any(|f| f.status != "removed" && same_path(&f.filename, path))
}

fn same_path(a: &str, b: &str) -> bool {
    if cfg!(any(windows, target_os = "macos")) {
        a.to_lowercase() == b.to_lowercase()
    } else {
        a == b
    }
}

/// Write `body` to `dest` by way of a file next to it, so `dest` is the old
/// file or the new one and never half of it.
fn write_whole(dest: &Path, body: &[u8]) -> std::io::Result<()> {
    let tmp = temp_beside(dest);
    let result = fs::write(&tmp, body).and_then(|()| {
        // The new file is another file: carry the old one's mode over (`+x`).
        #[cfg(unix)]
        if let Ok(old) = fs::metadata(dest) {
            fs::set_permissions(&tmp, old.permissions())?;
        }
        crate::anvil::rename_retrying(&tmp, dest)
    });
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

fn temp_beside(dest: &Path) -> PathBuf {
    dest.with_file_name(format!("{}.icrafttmp", dest.file_name().unwrap_or_default().to_string_lossy()))
}

/// Extensions the repo's `.gitattributes` checks out with CRLF. A test holds
/// this list to that file.
const CRLF_EXTENSIONS: &[&str] = &["bat", "cmd", "ps1", "psd1", "psm1"];

/// A blob from raw.githubusercontent.com is what git stores: LF. The branch zip
/// has gone through `.gitattributes`: CRLF for the Windows scripts, which
/// cmd.exe needs (a `goto` in an LF batch file can miss its label). Give a file
/// the line endings it has in the zip, so that both sync paths write the same
/// bytes.
fn checkout_line_endings(rel: &str, body: Vec<u8>) -> Vec<u8> {
    let crlf = Path::new(rel)
        .extension()
        .is_some_and(|e| CRLF_EXTENSIONS.iter().any(|c| e.eq_ignore_ascii_case(c)));
    if !crlf {
        return body;
    }
    let mut out = Vec::with_capacity(body.len() + body.len() / 32);
    for b in body {
        if b == b'\n' && out.last() != Some(&b'\r') {
            out.push(b'\r');
        }
        out.push(b);
    }
    out
}

/// Delete `rel` under `server_dir` because the pack dropped it: `Ok(true)` if a
/// file went, `Ok(false)` if there was none. The one place the diff sync
/// deletes, so it refuses [`SERVER_OWNED_FILES`] whatever the caller checked.
fn remove_synced_file(server_dir: &Path, rel: &str) -> std::io::Result<bool> {
    if is_server_owned(rel) {
        return Err(std::io::Error::new(
            std::io::ErrorKind::PermissionDenied,
            "this server's own file: a sync never deletes it",
        ));
    }
    match fs::remove_file(server_dir.join(rel)) {
        Ok(()) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e),
    }
}

// =============================================================================
// Phase 0 — full zip fallback
// =============================================================================

fn full_zip_sync(cfg: &ServerConfig, remote_sha: &str) -> Result<()> {
    let tmp_dir = std::env::temp_dir();
    let zip_path = tmp_dir.join("IridescentCraft-server-update.zip");
    let extract_dir = tmp_dir.join("IridescentCraft-server-update");

    // Cleanup leftovers from a prior failed run.
    let _ = fs::remove_file(&zip_path);
    let _ = fs::remove_dir_all(&extract_dir);

    log::info!("[sync] downloading full repository zip...");
    {
        let mut f = fs::File::create(&zip_path)
            .with_context(|| format!("create {}", zip_path.display()))?;
        github::fetch_zip(GITHUB_REPO_OWNER, GITHUB_REPO_NAME, GITHUB_REPO_BRANCH, &mut f)?;
        f.flush().ok();
    }
    let zip_size = fs::metadata(&zip_path)?.len();
    if zip_size < 100_000 {
        anyhow::bail!("downloaded zip too small ({zip_size} bytes) — likely failed");
    }
    log::info!("[sync] zip downloaded ({} MB), extracting", zip_size / (1024 * 1024));

    fs::create_dir_all(&extract_dir)?;
    extract_zip(&zip_path, &extract_dir)?;

    // The zip's top-level dir is `IridescentCraft-<branch>/`. Find it.
    let top_level = fs::read_dir(&extract_dir)?
        .filter_map(|e| e.ok())
        .find(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false))
        .ok_or_else(|| anyhow!("no top-level dir in extracted zip"))?
        .path();

    let src = top_level.join(REPO_SERVER_PATH.replace('\\', "/"));
    if !src.exists() {
        anyhow::bail!("expected {} inside extracted zip", src.display());
    }

    log::info!("[sync] mirroring {} -> {}", src.display(), cfg.server_dir.display());
    mirror_distro(&src, &cfg.server_dir)?;

    // The overlay above never deletes. For the trees that exist ONLY as authored
    // in the repo, drop what the repo no longer has (LIVE; see
    // `prune_to_repo_tree`). Runs while the extract is still on disk.
    for root in PRUNE_TO_REPO_TREE.iter().copied() {
        prune_to_repo_tree(&src, &cfg.server_dir, root);
    }

    // Expected-state deletion/repair pass: runs AFTER the non-deleting overlay
    // and BEFORE the extract dir is removed (repairs source from `src`). Closes
    // the strand-on-delete gap (repo deletions left orphaned files on disk after
    // a full-zip overlay forever -- the diff path already handles `removed`).
    // Mirrors phase0_sync.ps1 `Invoke-ExpectedStatePass`. Soft-fails: never
    // aborts the sync.
    //
    // This is the ONE path that can repair from a freshly-extracted source.
    // serve() ALSO runs a (delete-only) verify_expected_state on every launch
    // regardless of sync path, so the gap is closed on the diff + short-circuit
    // paths too -- but here we still run it with the extract source so a
    // lock-failed overlay copy can be repaired in place rather than deferred.
    expected_state_pass(&cfg.server_dir, Some(&src), "[sync] ");

    write_sha(&cfg.last_sha(), remote_sha)?;
    set_sync_status(SyncStatus::Updated);
    let _ = fs::remove_file(&zip_path);
    let _ = fs::remove_dir_all(&extract_dir);
    log::info!("[sync] full sync to {}", short_sha(remote_sha));
    Ok(())
}

// =============================================================================
// Phase 0 — prune repo-authored trees after a full-zip overlay (LIVE)
// =============================================================================
//
// Why this exists (2026-10-10): the full-zip overlay is non-deleting, and a
// batch that touches >= COMPARE_FILES_CAP files always takes the full-zip path,
// so exactly the big cleanups never propagated. The live box was still running
// 11 server scripts the repo had dropped or moved months earlier (hooks
// registered twice, `recipes/tier_skip.js` still adding recipes) and an 83-file
// `kubejs/data/apotheosis/affixes` tree that kept OVERRIDING the fixed Paxi
// affix pack. The manifest-based `expected_state_pass` below could not be
// switched live to fix that: its would-delete list on the same box was 159
// files, ~47 of them runtime-generated mod configs under `config/` that the repo
// never authored.
//
// So deletions go live only where they are unambiguous, and against the one
// source that cannot be stale: the tree just extracted from the zip. A file on
// disk under one of PRUNE_TO_REPO_TREE that the extracted repo tree does not
// contain is a repo deletion, by definition -- these trees are authored in the
// repo and nothing writes into them at runtime (KubeJS's own runtime output
// lives in kubejs/exported, kubejs/logs, kubejs/.cache and the files directly
// under kubejs/config, none of which is listed). `kubejs/config/icraft` is the
// pack's own (the boss and dimension registries, the liveness list; since
// 2026-10-13): the scripts only read it, so a file the repo drops there is a
// repo deletion like any other (operator ruling 20, 2026-10-14; before it, a
// dropped registry file stayed on a server that took the full-zip path).
// This is the same rule `mirror_mods` has always applied
// to stale `mods/.index/*.pw.toml`. It does not depend on `expected_state.json`
// at all, so a manifest that lags HEAD can neither delete a newly added script
// nor keep a deleted one alive.
//
// Safety:
//   * FAIL-KEEP: missing repo tree, walk error, or an implausibly large delete
//     set (more than PRUNE_MAX_PCT of the tree, e.g. a truncated extract) ->
//     delete nothing, warn loudly.
//   * `ICRAFT_EXPECTED_STATE_DRY=1` turns this into report-only too (one kill
//     switch for every delete pass).
//   * `config/` is deliberately NOT here; it stays report-only via
//     `expected_state_pass`.

/// Trees pruned to the extracted repo tree after a full-zip overlay.
const PRUNE_TO_REPO_TREE: &[&str] = &[
    "kubejs/server_scripts",
    "kubejs/startup_scripts",
    "kubejs/client_scripts",
    "kubejs/data",
    "kubejs/assets",
    "kubejs/config/icraft",
];

/// Refuse to prune a tree when more than this percentage of its files would be
/// deleted (a broken/truncated extract looks exactly like "the repo dropped
/// everything").
const PRUNE_MAX_PCT: usize = 25;

/// ...but always allow at least this many deletions, so a small tree can still
/// lose most of its files legitimately.
const PRUNE_MIN_ALLOWED: usize = 25;

/// Delete every file under `<dest_root>/<root>` that `<src>/<root>` (the freshly
/// extracted repo tree) does not contain. Soft-fails; never aborts the sync.
fn prune_to_repo_tree(src: &Path, dest_root: &Path, root: &str) {
    let dest_tree = join_rel(dest_root, root);
    if !dest_tree.is_dir() {
        return; // nothing on disk to prune
    }
    let src_tree = join_rel(src, root);
    if !src_tree.is_dir() {
        // The repo has no such tree at all: far more likely a bad extract than
        // a deliberate removal of the whole tree. FAIL-KEEP.
        log::warn!("[sync] [prune] {} is not in the extracted repo tree - keeping everything", root);
        return;
    }

    let mut on_disk: Vec<String> = Vec::new();
    if let Err(e) = collect_rel_files(&dest_tree, dest_root, &mut on_disk) {
        log::warn!("[sync] [prune] walk failed under {} ({}) - keeping everything", root, e);
        return;
    }

    let mut considered = 0usize;
    let mut stale: Vec<String> = Vec::new();
    for rel in on_disk {
        if is_volatile_dir(&rel) {
            continue; // runtime dirs are never repo-authored
        }
        considered += 1;
        if !join_rel(src, &rel).exists() {
            stale.push(rel);
        }
    }
    if stale.is_empty() {
        return;
    }

    let allowed = std::cmp::max(PRUNE_MIN_ALLOWED, considered * PRUNE_MAX_PCT / 100);
    if stale.len() > allowed {
        log::warn!(
            "[sync] [prune] {}: {} of {} files are not in the extracted repo tree (limit {}) - REFUSING to delete any; check the extract",
            root, stale.len(), considered, allowed
        );
        return;
    }

    let report_only = std::env::var("ICRAFT_EXPECTED_STATE_DRY").ok().as_deref() == Some("1");
    let mut deleted = 0usize;
    for rel in &stale {
        if report_only {
            log::info!("[sync] [prune]   would-delete {}", rel);
            continue;
        }
        match fs::remove_file(join_rel(dest_root, rel)) {
            Ok(()) => {
                deleted += 1;
                log::info!("[sync] [prune]   deleted {} (no longer in the repo)", rel);
            }
            Err(e) => log::warn!("[sync] [prune]   [FAIL] delete {}: {}", rel, e),
        }
    }
    if report_only {
        log::info!("[sync] [prune] {}: would-delete {} (ICRAFT_EXPECTED_STATE_DRY=1)", root, stale.len());
    } else {
        log::info!("[sync] [prune] {}: deleted {} of {} stale file(s)", root, deleted, stale.len());
    }
}

// =============================================================================
// Public entry point for the every-launch expected-state verify (item: run the
// drift verify even when the marker == HEAD, on the diff path, not only on
// full-zip). Called by serve() as an explicit phase so it runs regardless of
// which sync path github_diff took (or whether it short-circuited / failed
// open). `extract_src` is None here: there's no fresh zip to repair from, so
// repairs degrade to "fetch-needed" (logged; the next real sync overlays them),
// while DELETIONS of repo-dropped files still apply (when live). See
// `expected_state_pass` for the dry-run / live gating + safety notes.
// =============================================================================

/// Run the expected-state verify/repair pass against the live install, with no
/// extract source (delete + report; repairs become fetch-needed). Soft-fails.
pub fn verify_expected_state(cfg: &ServerConfig) {
    expected_state_pass(&cfg.server_dir, None, "[verify] ");
}

// =============================================================================
// Phase 0 — expected-state deletion/repair pass (full-zip overlay closer)
// =============================================================================
//
// The full-zip overlay above (`mirror_distro`) is NON-DELETING: it copies
// new/changed files over the live install but never removes files the repo
// dropped. Repo deletions therefore strand on consumers forever (the 8 stale
// affixes that aborted the live magic_weapon pool; packetfixer/tier_skip/probe;
// censused 2026-06-06). The DIFF path already handles status==removed; this pass
// closes the same gap for the full-zip path, using `expected_state.json` --
// generated from the repo tree over the managed roots -- as the single source of
// truth for what should exist.
//
// Mirrors `Invoke-ExpectedStatePass` in phase0_sync.ps1 (same log wording so
// operator greps work across the PS1 + Rust legs). Behavior after a full-zip
// overlay, per managed roots (kubejs/, config/, mods/.index/):
//   - on disk but NOT in manifest             -> DELETE (respecting volatile dirs)
//   - in manifest, hash MISMATCH, not volatile -> REPAIR from the extract copy
//                                                 (mismatch after overlay means a
//                                                 local write-protect/lock failure)
//   - in manifest, MISSING on disk            -> REPAIR (copy from extract), log
//   - in manifest, hash MISMATCH, volatile     -> KEEP LOCAL (mod rewrites this
//                                                 config at runtime)
//
// FAIL-KEEP: manifest missing/unparseable/empty -> delete NOTHING, warn loudly.
//
// DRY-RUN (default) — STILL DRY, deliberately. Item 1 wired this pass to run on
// EVERY serve()/Cycle (not just the rare full-zip), so the would-delete report
// is now produced every launch. But DELETION stays report-only until the
// operator signs off, for a concrete safety reason confirmed 2026-06-19:
// `expected_state.json` lags HEAD by the regen two-step (on disk it was at
// generated_from=09a7706a while HEAD had moved to 338bbb76, with three
// mods/.index `.pw.toml` already hash-drifted). A stale manifest that is MISSING
// a file added since its generated_from would flag that (legitimately-synced)
// file as "delete". So: review one Cycle's `would-delete` lines, confirm they're
// all genuine repo-deletions (not new content), THEN set ICRAFT_EXPECTED_STATE_DRY=0
// (or flip the const) to go live. REPAIRS are already safe on the serve() path:
// extract_src=None there, so a hash-mismatch becomes "fetch-needed" (logged, NOT
// applied), which is why a stale manifest can't revert the drifted `.pw.toml`.
//
// 2026-10-10: the review happened (159 would-delete on the live box) and the
// answer was NO for this pass as a whole -- ~47 of them were runtime-generated
// `config/` files. The unambiguous subset (repo-authored kubejs trees) now goes
// live through `prune_to_repo_tree` on the full-zip path instead, keyed on the
// extracted tree rather than this manifest. This pass stays the report for
// `config/` and for the every-launch verify.

/// Dry-run default. Deletions are report-only until an operator confirms the
/// `would-delete` report (see the block comment above for why this is NOT yet
/// auto-live). Going live: set `ICRAFT_EXPECTED_STATE_DRY=0` in the environment
/// (preferred — no rebuild) or flip this to `false`. Mirrors
/// `$ExpectedStateDryRun = $true` in phase0_sync.ps1.
const EXPECTED_STATE_DRY: bool = true;

/// Volatile runtime DIRS under managed roots: present only at runtime on a
/// consumer, never authored in the repo (so never in the manifest). The delete
/// pass MUST NOT touch them even though they are absent from the manifest. Keep
/// in lockstep with `$ExpectedStateVolatileDirs` in phase0_sync.ps1 and
/// `$VolatileDirs` in generate_expected_state.ps1.
const EXPECTED_STATE_VOLATILE_DIRS: &[&str] =
    &["kubejs/exported", "kubejs/logs", "kubejs/libraries", "kubejs/.cache"];

/// Any path segment equal to this is treated as a volatile dir (mirrors
/// `$ExpectedStateCacheDirName` in phase0_sync.ps1).
const EXPECTED_STATE_CACHE_DIR: &str = ".cache";

/// Manifest filename, sat at each distro root (here: `cfg.server_dir`).
const EXPECTED_STATE_FILE: &str = "expected_state.json";

#[derive(serde::Deserialize)]
struct ExpectedState {
    // version / generated_from are provenance only; deserialized so a malformed
    // shape is caught, but not otherwise consumed by the pass.
    #[allow(dead_code)]
    version: Option<u32>,
    #[allow(dead_code)]
    generated_from: Option<String>,
    roots: Option<Vec<String>>,
    files: Option<BTreeMap<String, ExpectedEntry>>,
}

#[derive(serde::Deserialize)]
struct ExpectedEntry {
    sha256: String,
    #[allow(dead_code)]
    size: Option<u64>,
    /// LIST but keep-local on hash mismatch (mod rewrites the config at runtime).
    /// serde defaults a missing key to false.
    #[serde(default)]
    volatile: bool,
}

/// True if `rel` (forward-slash relpath) is inside a volatile runtime dir.
fn is_volatile_dir(rel: &str) -> bool {
    for v in EXPECTED_STATE_VOLATILE_DIRS {
        if rel == *v || rel.starts_with(&format!("{v}/")) {
            return true;
        }
    }
    rel.split('/').any(|seg| seg == EXPECTED_STATE_CACHE_DIR)
}

/// Resolve dry-run: in-script default, overridable by ICRAFT_EXPECTED_STATE_DRY
/// (0 = live, 1 = dry). Mirrors the PS1 env override semantics.
fn expected_state_dry() -> bool {
    match std::env::var("ICRAFT_EXPECTED_STATE_DRY").ok().as_deref() {
        Some("1") => true,
        Some("0") => false,
        _ => EXPECTED_STATE_DRY,
    }
}

/// Post-overlay deletion/repair pass against `<dest_root>/expected_state.json`.
///
/// `dest_root` is the live distro root on disk (deletions/repairs land here, and
/// where the manifest is read from). `extract_src` is the freshly-extracted
/// distro root used as the repair source (`None` if it's already gone -> repairs
/// are reported as fetch-needed). `log_prefix` matches the PS1 `$LogPrefix`.
///
/// Soft-fails throughout (FAIL-KEEP): any problem -> log + delete nothing. Never
/// returns an error; the caller's sync must not abort because of this pass.
fn expected_state_pass(dest_root: &Path, extract_src: Option<&Path>, log_prefix: &str) {
    let dry = expected_state_dry();
    if dry {
        log::info!(
            "{}[expected-state] DRY-RUN mode (report-only). To go live: flip EXPECTED_STATE_DRY=false in sync.rs (or ICRAFT_EXPECTED_STATE_DRY=0).",
            log_prefix
        );
    } else {
        log::info!(
            "{}[expected-state] LIVE mode (deletions/repairs WILL be applied).",
            log_prefix
        );
    }

    let manifest_path = dest_root.join(EXPECTED_STATE_FILE);
    if !manifest_path.exists() {
        log::warn!(
            "{}[expected-state] manifest missing - skipping deletion pass",
            log_prefix
        );
        return;
    }

    let raw = match fs::read_to_string(&manifest_path) {
        Ok(s) => s,
        Err(e) => {
            log::warn!(
                "{}[expected-state] manifest unparseable ({}) - skipping deletion pass",
                log_prefix, e
            );
            return;
        }
    };
    if raw.trim().is_empty() {
        log::warn!(
            "{}[expected-state] manifest unparseable (empty manifest) - skipping deletion pass",
            log_prefix
        );
        return;
    }
    let manifest: ExpectedState = match serde_json::from_str(&raw) {
        Ok(m) => m,
        Err(e) => {
            log::warn!(
                "{}[expected-state] manifest unparseable ({}) - skipping deletion pass",
                log_prefix, e
            );
            return;
        }
    };

    let files = manifest.files.unwrap_or_default();
    let roots = manifest.roots.unwrap_or_default();
    if files.is_empty() || roots.is_empty() {
        log::warn!(
            "{}[expected-state] manifest empty/malformed (no files/roots) - skipping deletion pass",
            log_prefix
        );
        return;
    }

    // -- Pass 1: walk the live managed roots; find on-disk files NOT in manifest --
    let mut to_delete: Vec<String> = Vec::new();
    for root in &roots {
        // `root` may contain a forward slash (mods/.index); join segment-wise so
        // it works on Windows (the consumer's actual target).
        let root_path = join_rel(dest_root, root);
        if !root_path.exists() {
            continue;
        }
        let mut on_disk: Vec<String> = Vec::new();
        if let Err(e) = collect_rel_files(&root_path, dest_root, &mut on_disk) {
            // A walk error means we can't be sure what's on disk -> FAIL-KEEP for
            // this root rather than risk a wrong delete set.
            log::warn!(
                "{}[expected-state] walk failed under {} ({}) - skipping this root",
                log_prefix, root, e
            );
            continue;
        }
        for rel in on_disk {
            if is_volatile_dir(&rel) || is_server_owned(&rel) {
                continue; // never delete runtime dirs, or the server's own files
            }
            if !files.contains_key(&rel) {
                to_delete.push(rel);
            }
        }
    }

    // -- Pass 2: walk the manifest; find missing-on-disk + hash-mismatch --
    // A file the operator has overridden values in (Server Customizer,
    // overrides.rs) differs from the repo on purpose: it is reported as a local
    // override, never as something to repair.
    let overridden = crate::overrides::overridden_files(dest_root);
    let mut kept_override: Vec<String> = Vec::new();
    let mut to_repair: Vec<String> = Vec::new();
    let mut kept_volatile = 0usize;
    for (rel, entry) in &files {
        if is_server_owned(rel) {
            continue; // a manifest that lists one is wrong; the file is the server's
        }
        let target = join_rel(dest_root, rel);
        if !target.exists() {
            to_repair.push(rel.clone());
            continue;
        }
        let local_hash = match sha256_file(&target) {
            Ok(h) => h,
            Err(e) => {
                // Can't hash -> treat as needing repair rather than silently
                // trusting a possibly-corrupt file.
                log::warn!("{}[expected-state]   hash failed {}: {}", log_prefix, rel, e);
                to_repair.push(rel.clone());
                continue;
            }
        };
        if local_hash != entry.sha256.to_lowercase() {
            if entry.volatile {
                // Mod rewrites this config in place at runtime - the divergence is
                // expected. KEEP the local copy; do NOT overwrite from the zip.
                kept_volatile += 1;
            } else if overridden.contains(&rel.to_ascii_lowercase()) {
                kept_override.push(rel.clone());
            } else {
                to_repair.push(rel.clone());
            }
        }
    }
    for rel in &kept_override {
        log::info!(
            "{}[expected-state]   local-override {} (differs from the repo on purpose; see {})",
            log_prefix, rel, crate::overrides::FILE
        );
    }

    // -- Apply deletions --
    for rel in &to_delete {
        let target = join_rel(dest_root, rel);
        if dry {
            log::info!("{}[expected-state]   would-delete {}", log_prefix, rel);
        } else if let Err(e) = fs::remove_file(&target) {
            log::warn!("{}[expected-state]   [FAIL] delete {}: {}", log_prefix, rel, e);
        } else {
            log::info!("{}[expected-state]   deleted {}", log_prefix, rel);
        }
    }

    // -- Apply repairs (source from the just-extracted copy) --
    let mut fetch_needed = 0usize;
    for rel in &to_repair {
        let target = join_rel(dest_root, rel);
        let src_file = extract_src.map(|s| join_rel(s, rel));
        if dry {
            log::info!("{}[expected-state]   would-repair {}", log_prefix, rel);
        } else if let Some(src_file) = src_file.filter(|p| p.exists()) {
            let ok = ensure_parent(&target).is_ok() && fs::copy(&src_file, &target).is_ok();
            if ok {
                log::info!("{}[expected-state]   repaired {}", log_prefix, rel);
            } else {
                log::warn!("{}[expected-state]   [FAIL] repair {}", log_prefix, rel);
            }
        } else {
            fetch_needed += 1;
            log::warn!(
                "{}[expected-state]   fetch-needed {} (not in extract; re-run sync)",
                log_prefix, rel
            );
        }
    }

    // Summary line: wording matched to phase0_sync.ps1 so cross-leg greps work.
    let (verb, verb2) = if dry {
        ("would-delete", "would-repair")
    } else {
        ("deleted", "repaired")
    };
    let mut summary = format!(
        "{}expected-state: {} {}, {} {}",
        log_prefix, verb, to_delete.len(), verb2, to_repair.len()
    );
    if kept_volatile > 0 {
        summary.push_str(&format!(", kept-volatile {kept_volatile}"));
    }
    if !kept_override.is_empty() {
        summary.push_str(&format!(", local-override {}", kept_override.len()));
    }
    if let Some(headline) = crate::overrides::headline(dest_root) {
        log::info!("{}[expected-state] intentional: {} (re-applied before every server start)", log_prefix, headline);
    }
    if fetch_needed > 0 {
        summary.push_str(&format!(", fetch-needed {fetch_needed}"));
    }
    log::info!("{}", summary);
}

/// Join a forward-slash relpath onto a base path, one segment at a time so it
/// resolves correctly on Windows (where the consumer actually runs). Mirrors the
/// PS1 `$rel -replace '/', '\'` + Join-Path.
fn join_rel(base: &Path, rel: &str) -> PathBuf {
    let mut p = base.to_path_buf();
    for seg in rel.split('/') {
        if !seg.is_empty() {
            p.push(seg);
        }
    }
    p
}

/// Recursively collect files under `dir`, pushing each one's path RELATIVE TO
/// `base` (forward-slash separated, matching manifest relpaths). Hand-rolled
/// recursion (no walkdir dep) consistent with `mirror_recursive`.
fn collect_rel_files(dir: &Path, base: &Path, out: &mut Vec<String>) -> std::io::Result<()> {
    for e in fs::read_dir(dir)? {
        let e = e?;
        let path = e.path();
        let ft = e.file_type()?;
        if ft.is_dir() {
            collect_rel_files(&path, base, out)?;
        } else if ft.is_file() {
            if let Ok(rel) = path.strip_prefix(base) {
                // Normalise to forward slashes (manifest keys use '/').
                let rel_str = rel.to_string_lossy().replace('\\', "/");
                out.push(rel_str);
            }
        }
    }
    Ok(())
}

/// Lowercase hex SHA-256 of a file, streamed in 8 KiB chunks. Matches the
/// manifest's digest format (and PS1 `Get-FileHash -Algorithm SHA256` lowered).
/// Note: this is the cryptographic hash for manifest verification -- distinct
/// from `hash_file()` (a cheap non-crypto DefaultHasher used for the
/// self-update files_differ check).
fn sha256_file(p: &Path) -> std::io::Result<String> {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    let mut f = fs::File::open(p)?;
    let mut buf = [0u8; 8192];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(digest.len() * 2);
    for b in digest {
        hex.push_str(&format!("{b:02x}"));
    }
    Ok(hex)
}

/// Lowercase hex SHA-256 of an in-memory byte buffer (used to validate a
/// re-fetched custom jar against the manifest before committing it to disk).
fn sha256_bytes(bytes: &[u8]) -> String {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    let mut hex = String::with_capacity(64);
    for b in hasher.finalize() {
        hex.push_str(&format!("{b:02x}"));
    }
    hex
}

/// Mirror the zip's `server_distribution/` into the install dir. Three
/// special cases match phase0_sync.ps1 Step 3B:
///   - `mods/.index/`: copy new + delete stale `.pw.toml`
///   - `mods/`: per-jar copy with delete-then-write retry
///   - self-update files: stage as `<file>.new` if hash differs
///
/// Excluded dirs (world/logs/etc.) are skipped at the top level.
fn mirror_distro(src: &Path, dest: &Path) -> Result<()> {
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let name = entry.file_name();
        let name_str = name.to_string_lossy().to_string();
        let from = entry.path();
        let ft = entry.file_type()?;

        if ft.is_dir() && EXCLUDED_DIRS.contains(&name_str.as_str()) {
            log::debug!("[sync]   skip excluded dir: {}", name_str);
            continue;
        }

        if ft.is_file() && is_server_owned(&name_str) {
            log::info!("[sync]   [kept] {} is this server's own: not copied from the pack", name_str);
            continue;
        }

        if name_str == "mods" && ft.is_dir() {
            mirror_mods(&from, &dest.join("mods"))?;
            continue;
        }

        if SELF_UPDATE_FILES.iter().any(|s| s == &name_str) && ft.is_file() {
            let target = dest.join(&name_str);
            if files_differ(&from, &target).unwrap_or(true) {
                let staged = target.with_file_name(format!("{name_str}.new"));
                fs::copy(&from, &staged)
                    .with_context(|| format!("stage {} -> {}", from.display(), staged.display()))?;
                log::info!("[sync]   [staged] {}", name_str);
            }
            continue;
        }

        let to = dest.join(&name_str);
        if ft.is_dir() {
            mirror_recursive(&from, &to)?;
            log::debug!("[sync]   [dir]  {}", name_str);
        } else {
            ensure_parent(&to)?;
            // delete-then-write to bypass intermittent AV locks on
            // bytecode-patched jars (Patchouli, ars_nouveau).
            let _ = fs::remove_file(&to);
            copy_with_retry(&from, &to, 3)?;
            log::debug!("[sync]   [file] {}", name_str);
        }
    }
    Ok(())
}

fn mirror_mods(src_mods: &Path, dest_mods: &Path) -> Result<()> {
    let dest_index = dest_mods.join(".index");
    fs::create_dir_all(&dest_index)?;

    // Copy .index/* (the packwiz manifest) and delete stale pw.toml.
    let src_index = src_mods.join(".index");
    if src_index.is_dir() {
        // Copy new entries
        for e in fs::read_dir(&src_index)? {
            let e = e?;
            let to = dest_index.join(e.file_name());
            if e.file_type()?.is_file() {
                fs::copy(e.path(), &to)?;
            }
        }
        // Delete stale .pw.toml not present in src
        if let Ok(rd) = fs::read_dir(&dest_index) {
            for e in rd.flatten() {
                let n = e.file_name();
                if !n.to_string_lossy().ends_with(".pw.toml") { continue; }
                if !src_index.join(&n).exists() {
                    let _ = fs::remove_file(e.path());
                    log::info!("[sync]   [cleanup] removed stale: {}", n.to_string_lossy());
                }
            }
        }
    }

    // Copy custom jars (any .jar at top level of mods/).
    fs::create_dir_all(dest_mods)?;
    for e in fs::read_dir(src_mods)? {
        let e = e?;
        if !e.file_type()?.is_file() { continue; }
        let n = e.file_name();
        if !n.to_string_lossy().ends_with(".jar") { continue; }
        // Copy beside it, then swap: a copy that fails must leave the jar that
        // was there (a start without it would drop its blocks and items).
        let to = dest_mods.join(&n);
        let tmp = temp_beside(&to);
        if let Err(err) = copy_with_retry(&e.path(), &tmp, 3).and_then(|()| {
            crate::anvil::rename_retrying(&tmp, &to).with_context(|| format!("move {} into place", to.display()))
        }) {
            let _ = fs::remove_file(&tmp);
            return Err(err);
        }
    }
    Ok(())
}

// =============================================================================
// Helpers
// =============================================================================

fn is_excluded(rel: &str) -> bool {
    EXCLUDED_DIRS.iter().any(|d| {
        rel == *d || rel.starts_with(&format!("{d}/")) || rel.starts_with(&format!("{d}\\"))
    })
}

fn read_local_sha(path: &Path) -> Option<String> {
    fs::read_to_string(path).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn write_sha(path: &Path, sha: &str) -> Result<()> {
    // Match phase0_sync.ps1: ASCII, no trailing newline.
    fs::write(path, sha.as_bytes()).with_context(|| format!("write {}", path.display()))
}

fn short_sha(s: &str) -> String {
    s.chars().take(7).collect()
}

fn ensure_parent(p: &Path) -> Result<()> {
    if let Some(parent) = p.parent() {
        fs::create_dir_all(parent)
            .with_context(|| format!("mkdir {}", parent.display()))?;
    }
    Ok(())
}

fn copy_with_retry(from: &Path, to: &Path, attempts: u32) -> Result<()> {
    let mut last_err = None;
    for i in 1..=attempts {
        match fs::copy(from, to) {
            Ok(_) => return Ok(()),
            Err(e) => {
                if i < attempts {
                    std::thread::sleep(std::time::Duration::from_millis(500));
                }
                last_err = Some(e);
            }
        }
    }
    Err(anyhow!(
        "copy {} -> {} failed after {} attempts: {}",
        from.display(), to.display(), attempts,
        last_err.map(|e| e.to_string()).unwrap_or_default()
    ))
}

fn files_differ(a: &Path, b: &Path) -> std::io::Result<bool> {
    if !b.exists() { return Ok(true); }
    Ok(hash_file(a)? != hash_file(b)?)
}

fn hash_file(p: &Path) -> std::io::Result<u64> {
    use std::collections::hash_map::DefaultHasher;
    use std::hash::Hasher;
    let mut hasher = DefaultHasher::new();
    let mut f = fs::File::open(p)?;
    let mut buf = [0u8; 8192];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 { break; }
        hasher.write(&buf[..n]);
    }
    Ok(hasher.finish())
}

fn mirror_recursive(src: &Path, dst: &Path) -> Result<()> {
    fs::create_dir_all(dst)?;
    for e in fs::read_dir(src)? {
        let e = e?;
        let from = e.path();
        let to = dst.join(e.file_name());
        if e.file_type()?.is_dir() {
            mirror_recursive(&from, &to)?;
        } else {
            ensure_parent(&to)?;
            let _ = fs::remove_file(&to);
            copy_with_retry(&from, &to, 3)?;
        }
    }
    Ok(())
}

fn extract_zip(zip_path: &Path, into: &Path) -> Result<()> {
    let f = fs::File::open(zip_path).with_context(|| format!("open {}", zip_path.display()))?;
    let mut archive = zip::ZipArchive::new(f).context("read zip")?;
    for i in 0..archive.len() {
        let mut entry = archive.by_index(i).context("zip entry")?;
        let Some(rel) = entry.enclosed_name().map(PathBuf::from) else { continue };
        let out = into.join(&rel);
        if entry.is_dir() {
            fs::create_dir_all(&out)?;
        } else {
            ensure_parent(&out)?;
            let mut sink = fs::File::create(&out)
                .with_context(|| format!("create {}", out.display()))?;
            std::io::copy(&mut entry, &mut sink)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("icraft-sync-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn server_owned_files_are_root_files_only() {
        for name in SERVER_OWNED_FILES {
            assert!(is_server_owned(name), "{name}");
        }
        assert!(is_server_owned("Whitelist.JSON"));
        for other in [
            "server.properties",
            "config/aether/sun_altar_whitelist.json",
            "config/whitelist.json",
            "world/ops.json",
            "kubejs/data/usercache.json",
            "whitelist.json.bak",
            "",
        ] {
            assert!(!is_server_owned(other), "{other}");
        }
    }

    #[test]
    fn a_removed_entry_never_deletes_a_server_owned_file() {
        let dir = scratch("removed");
        fs::create_dir_all(dir.join("kubejs")).unwrap();
        fs::write(dir.join("kubejs").join("old.js"), "x").unwrap();
        for name in SERVER_OWNED_FILES {
            fs::write(dir.join(name), "LIVE").unwrap();
            assert!(remove_synced_file(&dir, name).is_err(), "{name}");
            assert_eq!(fs::read_to_string(dir.join(name)).unwrap(), "LIVE");
        }
        // Pack content the pack dropped still goes.
        assert!(remove_synced_file(&dir, "kubejs/old.js").unwrap());
        assert!(!dir.join("kubejs").join("old.js").exists());
        assert!(!remove_synced_file(&dir, "kubejs/old.js").unwrap(), "already gone is not an error");
        let _ = fs::remove_dir_all(&dir);
    }

    /// 2026-10-11: the server's log mirror was taken out of the pack repo
    /// (`server_distribution/TesterLogs/Server Logs`, 400+ files). Those
    /// deletions reach every server as `removed` entries of a diff sync. The
    /// launcher of that day and before staged its logs in that very folder, and
    /// the new one stages in `.icraft_log_stage`: neither may lose a file to
    /// the sync, while pack content the pack dropped still goes.
    #[test]
    fn removing_the_log_mirror_from_the_pack_deletes_nothing_on_the_server() {
        let dir = scratch("mirror-removed");
        let cfg = ServerConfig::from_path(&dir);
        let old_stage = dir.join("TesterLogs").join("Server Logs");
        let new_stage = dir.join(crate::logpush::STAGE_DIR);
        fs::create_dir_all(old_stage.join("kubejs")).unwrap();
        fs::create_dir_all(&new_stage).unwrap();
        fs::create_dir_all(dir.join("kubejs").join("server_scripts")).unwrap();
        fs::write(old_stage.join("latest.log"), "staged").unwrap();
        fs::write(old_stage.join("kubejs").join("server.log"), "staged").unwrap();
        fs::write(new_stage.join("latest.log"), "staged").unwrap();
        fs::write(dir.join("kubejs").join("server_scripts").join("old.js"), "x").unwrap();

        let removed = |path: &str| github::ChangedFile { filename: path.to_string(), status: "removed".to_string(), previous_filename: None };
        let files = vec![
            removed(".minecraft/server_distribution/TesterLogs/Server Logs/latest.log"),
            removed(".minecraft/server_distribution/TesterLogs/Server Logs/kubejs/server.log"),
            // The dead second mirror: not under the server's part of the repo at all.
            removed(".minecraft/TesterLogs/Server Logs/latest.log"),
            // Should the pack ever carry a path with the staging folder's name.
            removed(".minecraft/server_distribution/.icraft_log_stage/latest.log"),
            removed(".minecraft/server_distribution/kubejs/server_scripts/old.js"),
        ];
        diff_sync(&cfg, &files, "0123456789abcdef0123456789abcdef01234567", &None).unwrap();

        assert_eq!(fs::read_to_string(old_stage.join("latest.log")).unwrap(), "staged");
        assert_eq!(fs::read_to_string(old_stage.join("kubejs").join("server.log")).unwrap(), "staged");
        assert_eq!(fs::read_to_string(new_stage.join("latest.log")).unwrap(), "staged");
        assert!(!dir.join("kubejs").join("server_scripts").join("old.js").exists(), "dropped pack content still goes");
        // Nothing failed, so the marker moved on: the sync is not retried.
        assert_eq!(fs::read_to_string(cfg.last_sha()).unwrap().trim(), "0123456789abcdef0123456789abcdef01234567");

        // The full-zip overlay does not write into either folder.
        let zip = dir.join("zip");
        fs::create_dir_all(zip.join("TesterLogs").join("Server Logs")).unwrap();
        fs::create_dir_all(zip.join(crate::logpush::STAGE_DIR)).unwrap();
        fs::write(zip.join("TesterLogs").join("Server Logs").join("latest.log"), "from the zip").unwrap();
        fs::write(zip.join(crate::logpush::STAGE_DIR).join("latest.log"), "from the zip").unwrap();
        mirror_distro(&zip, &dir).unwrap();
        assert_eq!(fs::read_to_string(old_stage.join("latest.log")).unwrap(), "staged");
        assert_eq!(fs::read_to_string(new_stage.join("latest.log")).unwrap(), "staged");
        let _ = fs::remove_dir_all(&dir);
    }

    /// The GC log folder is the launcher's own: should the pack ever carry a
    /// path of that name, neither sync writes or deletes in it.
    #[test]
    fn no_sync_touches_the_gc_log() {
        let dir = scratch("gc-log");
        let cfg = ServerConfig::from_path(&dir);
        fs::create_dir_all(cfg.gc_log_dir()).unwrap();
        fs::write(cfg.gc_log_dir().join("gc.log"), "this run").unwrap();
        fs::write(cfg.gc_log_dir().join("gc.log.0"), "last run").unwrap();

        let removed = |path: &str| github::ChangedFile { filename: path.to_string(), status: "removed".to_string(), previous_filename: None };
        let files = vec![removed(".minecraft/server_distribution/gc-logs/gc.log.0")];
        diff_sync(&cfg, &files, "0123456789abcdef0123456789abcdef01234567", &None).unwrap();
        assert_eq!(fs::read_to_string(cfg.gc_log_dir().join("gc.log.0")).unwrap(), "last run");

        let zip = dir.join("zip");
        fs::create_dir_all(zip.join(crate::config::GC_LOG_DIR)).unwrap();
        fs::write(zip.join(crate::config::GC_LOG_DIR).join("gc.log"), "from the zip").unwrap();
        mirror_distro(&zip, &dir).unwrap();
        assert_eq!(fs::read_to_string(cfg.gc_log_dir().join("gc.log")).unwrap(), "this run");
        let _ = fs::remove_dir_all(&dir);
    }

    /// After a full-zip overlay, a file the repo dropped from one of the
    /// pack's own trees goes, `kubejs/config/icraft` (the registries) included;
    /// what KubeJS writes itself, directly under `kubejs/config`, stays.
    #[test]
    fn the_prune_covers_the_packs_part_of_kubejs_config() {
        let root = scratch("prune");
        let (src, dest) = (root.join("zip"), root.join("server"));
        let put = |base: &Path, rel: &str| {
            let p = join_rel(base, rel);
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, rel).unwrap();
        };
        for rel in [
            "kubejs/config/icraft/registry/bosses.json",
            "kubejs/config/icraft/registry/dimensions.json",
            "kubejs/config/icraft/live/expected.json",
            "kubejs/config/common.properties",
            "kubejs/server_scripts/a.js",
        ] {
            put(&src, rel);
            put(&dest, rel);
        }
        // Dropped by the repo: a registry file and a script.
        put(&dest, "kubejs/config/icraft/registry/old_roster.json");
        put(&dest, "kubejs/server_scripts/gone.js");
        // KubeJS's own, never in the repo.
        put(&dest, "kubejs/config/client.properties");
        put(&dest, "kubejs/config/some-runtime-file.json");

        assert!(PRUNE_TO_REPO_TREE.contains(&"kubejs/config/icraft"));
        assert!(!PRUNE_TO_REPO_TREE.contains(&"kubejs/config"), "KubeJS writes its own files there");
        for tree in PRUNE_TO_REPO_TREE.iter().copied() {
            prune_to_repo_tree(&src, &dest, tree);
        }
        assert!(!join_rel(&dest, "kubejs/config/icraft/registry/old_roster.json").exists());
        assert!(!join_rel(&dest, "kubejs/server_scripts/gone.js").exists());
        for kept in [
            "kubejs/config/icraft/registry/bosses.json",
            "kubejs/config/icraft/registry/dimensions.json",
            "kubejs/config/icraft/live/expected.json",
            "kubejs/config/common.properties",
            "kubejs/config/client.properties",
            "kubejs/config/some-runtime-file.json",
            "kubejs/server_scripts/a.js",
        ] {
            assert!(join_rel(&dest, kept).exists(), "{kept}");
        }

        // A zip without the tree at all (a bad extract): nothing is deleted.
        let empty = root.join("empty-zip");
        fs::create_dir_all(&empty).unwrap();
        prune_to_repo_tree(&empty, &dest, "kubejs/config/icraft");
        assert!(join_rel(&dest, "kubejs/config/icraft/registry/bosses.json").exists());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn the_full_zip_overlay_leaves_server_owned_files_alone() {
        let root = scratch("overlay");
        let (src, dest) = (root.join("zip"), root.join("server"));
        fs::create_dir_all(src.join("config")).unwrap();
        fs::create_dir_all(&dest).unwrap();
        // The zip of a commit that still tracks them, as empty lists.
        for name in SERVER_OWNED_FILES {
            fs::write(src.join(name), "[]").unwrap();
        }
        fs::write(src.join("server.properties"), "white-list=false\n").unwrap();
        fs::write(src.join("config").join("a.toml"), "a = 1\n").unwrap();
        // The server has a real whitelist, and no ops file yet.
        fs::write(dest.join("whitelist.json"), "LIVE").unwrap();
        fs::write(dest.join("server.properties"), "white-list=true\n").unwrap();

        mirror_distro(&src, &dest).unwrap();

        assert_eq!(fs::read_to_string(dest.join("whitelist.json")).unwrap(), "LIVE");
        assert!(!dest.join("ops.json").exists(), "left for the game to create");
        // Everything else is still the pack's.
        assert_eq!(fs::read_to_string(dest.join("server.properties")).unwrap(), "white-list=false\n");
        assert_eq!(fs::read_to_string(dest.join("config").join("a.toml")).unwrap(), "a = 1\n");
        let _ = fs::remove_dir_all(&root);
    }

    const PACK: &str = ".minecraft/server_distribution";
    const HEAD: &str = "0123456789abcdef0123456789abcdef01234567";

    fn entry(status: &str, path: &str, from: Option<&str>) -> github::ChangedFile {
        let full = |p: &str| if p.starts_with("//") { p[2..].to_string() } else { format!("{PACK}/{p}") };
        github::ChangedFile { filename: full(path), status: status.to_string(), previous_filename: from.map(full) }
    }

    fn put(dir: &Path, rel: &str, body: &str) {
        let p = join_rel(dir, rel);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, body).unwrap();
    }

    /// The names on disk as they are spelled there.
    fn names(dir: &Path) -> Vec<String> {
        let mut v: Vec<String> = fs::read_dir(dir).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
        v.sort();
        v
    }

    #[test]
    fn the_compare_answer_gives_a_renamed_files_old_path() {
        let c: github::Compare = serde_json::from_str(
            r#"{"status":"ahead","files":[
                {"filename":"b.js","status":"renamed","previous_filename":"a.js"},
                {"filename":"c.js","status":"modified"}]}"#,
        ).unwrap();
        assert_eq!(c.files[0].previous_filename.as_deref(), Some("a.js"));
        assert_eq!(c.files[1].previous_filename, None);
    }

    /// D2 of the 2026-12-28 audit: the old copy of a renamed script stayed.
    #[test]
    fn a_renamed_file_leaves_its_old_path() {
        let dir = scratch("renamed");
        let cfg = ServerConfig::from_path(&dir);
        put(&dir, "kubejs/server_scripts/old.js", "v1");
        put(&dir, "kubejs/server_scripts/moved_out.js", "v1");
        put(&dir, "kubejs/server_scripts/template.js", "v1");
        put(&dir, "whitelist.json", "LIVE");
        put(&dir, "world/a.dat", "LIVE");
        let files = [
            entry("renamed", "kubejs/server_scripts/sub/new.js", Some("kubejs/server_scripts/old.js")),
            // Out of the server's part of the repo: a deletion, as far as it goes.
            entry("renamed", "//docs/moved_out.js", Some("kubejs/server_scripts/moved_out.js")),
            // A copy's source is still in the repo.
            entry("copied", "kubejs/server_scripts/copy.js", Some("kubejs/server_scripts/template.js")),
            // Never the server's own files, nor the excluded folders.
            entry("renamed", "config/list.json", Some("whitelist.json")),
            entry("renamed", "config/a.dat", Some("world/a.dat")),
            // Into the server's part from elsewhere, and one already gone.
            entry("renamed", "config/in.toml", Some("//.minecraft/config/in.toml")),
            entry("renamed", "config/z.toml", Some("config/never_here.toml")),
        ];
        diff_sync_with(&cfg, &files, HEAD, &None, &|p| Ok(p.as_bytes().to_vec())).unwrap();
        assert_eq!(names(&dir.join("kubejs").join("server_scripts")), ["copy.js", "sub", "template.js"]);
        assert_eq!(fs::read_to_string(join_rel(&dir, "kubejs/server_scripts/sub/new.js")).unwrap(), format!("{PACK}/kubejs/server_scripts/sub/new.js"));
        assert_eq!(fs::read_to_string(dir.join("whitelist.json")).unwrap(), "LIVE");
        assert_eq!(fs::read_to_string(join_rel(&dir, "world/a.dat")).unwrap(), "LIVE");
        assert_eq!(names(&dir.join("config")), ["a.dat", "in.toml", "list.json", "z.toml"]);
        assert_eq!(fs::read_to_string(cfg.last_sha()).unwrap(), HEAD);
        let _ = fs::remove_dir_all(&dir);
    }

    /// `a.js` -> `b.js` while another file becomes `a.js`: that is the pack's
    /// `a.js` now, whichever entry comes first.
    #[test]
    fn an_old_path_that_is_in_use_again_is_not_deleted() {
        for reversed in [false, true] {
            let dir = scratch(if reversed { "reused-r" } else { "reused" });
            let cfg = ServerConfig::from_path(&dir);
            put(&dir, "kubejs/a.js", "old a");
            put(&dir, "kubejs/c.js", "old c");
            let mut files = vec![
                entry("renamed", "kubejs/b.js", Some("kubejs/a.js")),
                entry("renamed", "kubejs/a.js", Some("kubejs/c.js")),
            ];
            if reversed { files.reverse(); }
            diff_sync_with(&cfg, &files, HEAD, &None, &|p| Ok(p.as_bytes().to_vec())).unwrap();
            assert_eq!(names(&dir.join("kubejs")), ["a.js", "b.js"]);
            assert!(fs::read_to_string(join_rel(&dir, "kubejs/a.js")).unwrap().ends_with("/a.js"));
            let _ = fs::remove_dir_all(&dir);
        }
    }

    /// A rename that changes case only is one file on Windows, whether git
    /// reports it as a rename or as a removal and an addition.
    #[test]
    fn a_case_only_rename_does_not_delete_the_file() {
        let shapes: [Vec<github::ChangedFile>; 3] = [
            vec![entry("renamed", "kubejs/readme.js", Some("kubejs/README.js"))],
            vec![entry("removed", "kubejs/README.js", None), entry("added", "kubejs/readme.js", None)],
            vec![entry("added", "kubejs/readme.js", None), entry("removed", "kubejs/README.js", None)],
        ];
        for (i, files) in shapes.iter().enumerate() {
            let dir = scratch(&format!("case-{i}"));
            let cfg = ServerConfig::from_path(&dir);
            put(&dir, "kubejs/README.js", "old");
            diff_sync_with(&cfg, files, HEAD, &None, &|_| Ok(b"new".to_vec())).unwrap();
            let left = names(&dir.join("kubejs"));
            assert_eq!(left.len(), 1, "{i}: {left:?}");
            assert!(left[0].eq_ignore_ascii_case("readme.js"));
            assert_eq!(fs::read_to_string(join_rel(&dir, "kubejs/readme.js")).unwrap(), "new", "{i}");
            let _ = fs::remove_dir_all(&dir);
        }
    }

    #[test]
    fn a_rename_whose_download_fails_keeps_the_old_copy_and_is_retried() {
        let dir = scratch("rename-fails");
        let cfg = ServerConfig::from_path(&dir);
        put(&dir, "kubejs/old.js", "v1");
        put(&dir, "kubejs/kept.js", "v1");
        let files = [entry("renamed", "kubejs/new.js", Some("kubejs/old.js")), entry("modified", "kubejs/kept.js", None)];
        diff_sync_with(&cfg, &files, HEAD, &None, &|_| Err(anyhow!("offline"))).unwrap();
        assert_eq!(names(&dir.join("kubejs")), ["kept.js", "old.js"]);
        assert_eq!(fs::read_to_string(join_rel(&dir, "kubejs/kept.js")).unwrap(), "v1");
        assert!(!cfg.last_sha().exists(), "not marked as synced: the next start does it again");
        diff_sync_with(&cfg, &files, HEAD, &None, &|_| Ok(b"v2".to_vec())).unwrap();
        assert_eq!(names(&dir.join("kubejs")), ["kept.js", "new.js"]);
        assert!(cfg.last_sha().exists());
        let _ = fs::remove_dir_all(&dir);
    }

    /// The branch zip gives Windows scripts CRLF, raw downloads LF: both sync
    /// paths must leave the same bytes. The rules are the repo's own.
    #[test]
    fn windows_scripts_are_written_with_the_line_endings_of_the_zip() {
        let dir = scratch("eol");
        let cfg = ServerConfig::from_path(&dir);
        let files: Vec<_> = ["tools.bat", "sub/UPPER.PS1", "mixed.cmd", "run.sh", "kubejs/a.js", "iridescentserver.bat"]
            .iter().map(|p| entry("modified", p, None)).collect();
        diff_sync_with(&cfg, &files, HEAD, &None, &|p| {
            Ok(if p.ends_with("mixed.cmd") { b"a\r\nb\nc".to_vec() } else { b"a\n\nb\n".to_vec() })
        }).unwrap();
        let read = |rel: &str| fs::read(join_rel(&dir, rel)).unwrap();
        assert_eq!(read("tools.bat"), b"a\r\n\r\nb\r\n");
        assert_eq!(read("sub/UPPER.PS1"), b"a\r\n\r\nb\r\n");
        assert_eq!(read("mixed.cmd"), b"a\r\nb\r\nc");
        assert_eq!(read("iridescentserver.bat.new"), b"a\r\n\r\nb\r\n", "a staged script too");
        assert_eq!(read("run.sh"), b"a\n\nb\n");
        assert_eq!(read("kubejs/a.js"), b"a\n\nb\n");
        assert!(!names(&dir).iter().any(|n| n.ends_with(".icrafttmp")));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_crlf_extensions_are_those_of_gitattributes() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../.gitattributes");
        let Ok(text) = fs::read_to_string(&path) else { return }; // built outside the pack repo
        let mut listed: Vec<&str> = text.lines()
            .filter(|l| !l.trim_start().starts_with('#') && l.split_whitespace().any(|w| w == "eol=crlf"))
            .map(|l| l.split_whitespace().next().unwrap().strip_prefix("*.").expect("a CRLF rule that is not for an extension"))
            .collect();
        listed.sort_unstable();
        assert_eq!(listed, CRLF_EXTENSIONS);
    }

    /// A custom jar this server's index names is fetched when it is missing;
    /// one the manifest lists for the clients is not. Wrong bytes change nothing.
    #[test]
    fn missing_and_drifted_custom_jars_are_fetched_and_checked() {
        let dir = scratch("custom");
        let cfg = ServerConfig::from_path(&dir);
        let sha = sha256_bytes(b"right");
        let jars: Vec<String> = ["gone.jar", "drifted.jar", "fine.jar", "client_only.jar"]
            .iter().map(|n| format!(r#""{n}":{{"sha256":"{sha}"}}"#)).collect();
        put(&dir, crate::config::CUSTOM_JARS_MANIFEST_FILE, &format!(r#"{{"jars":{{{}}}}}"#, jars.join(",")));
        for n in ["gone", "drifted", "fine"] {
            put(&dir, &format!("mods/.index/{n}.pw.toml"), &format!("filename = '{n}.jar'\nside = 'both'\n"));
        }
        put(&dir, "mods/drifted.jar", "older");
        put(&dir, "mods/fine.jar", "right");

        verify_custom_jars_with(&cfg, HEAD, &|_| Ok(b"not the jar".to_vec()));
        verify_custom_jars_with(&cfg, HEAD, &|_| Err(anyhow!("offline")));
        assert_eq!(names(&dir.join("mods")), [".index", "drifted.jar", "fine.jar"]);
        assert_eq!(fs::read_to_string(join_rel(&dir, "mods/drifted.jar")).unwrap(), "older");

        let asked = Mutex::new(Vec::new());
        verify_custom_jars_with(&cfg, HEAD, &|p| { asked.lock().unwrap().push(p.to_string()); Ok(b"right".to_vec()) });
        let mut asked = asked.into_inner().unwrap();
        asked.sort();
        assert_eq!(asked, [format!("{PACK}/mods/drifted.jar"), format!("{PACK}/mods/gone.jar")]);
        for n in ["gone.jar", "drifted.jar", "fine.jar"] {
            assert_eq!(fs::read_to_string(dir.join("mods").join(n)).unwrap(), "right", "{n}");
        }
        assert!(!dir.join("mods").join("client_only.jar").exists());
        let _ = fs::remove_dir_all(&dir);
    }
}
