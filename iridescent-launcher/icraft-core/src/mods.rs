//! Mod-folder hygiene — strip client mods, update_mods, cleanup.
//!
//! v0.3: native ports of the three PowerShell scripts.
//!   - `update_mods`        — diff TOML allowlist vs disk, download new
//!                            versions, then remove old versions of same mod
//!   - `start_guard`        — no start while a mod has no jar at all
//!   - `cleanup_stale_jars` — strict allowlist enforcement: any jar
//!                            not in TOMLs and not in customJars gets
//!                            deleted
//!   - `strip_client_mods`  — substring-match against the client-only
//!                            list and delete any matches that snuck in
//!                            (e.g. accidentally synced from a client
//!                            distro)

use anyhow::Result;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use crate::config::{ServerConfig, CUSTOM_JARS, DENY_LIST_PATTERNS};
use crate::digest::{hash_file, Algorithm};
use crate::http;
use crate::packwiz::{self, PackwizMod, Side, FORCE_SKIP_PATTERNS};

const USER_AGENT: &str = "Mozilla/5.0 IridescentCraft-Updater";

// =============================================================================
// strip_client_mods
// =============================================================================

/// Toggle for the destructive flows. `dry_run = true` logs what
/// would be removed/downloaded without touching disk or the network.
#[derive(Debug, Clone, Copy)]
pub struct ModSyncOpts { pub dry_run: bool }

impl ModSyncOpts {
    pub fn live() -> Self { Self { dry_run: false } }
    pub fn dry()  -> Self { Self { dry_run: true  } }
}

/// Delete any jar in `mods/` whose filename matches a FORCE_SKIP
/// pattern (rendering mods, FTB suite, etc.). Defensive cleanup for
/// the case where a client-distro sync accidentally landed here.
pub fn strip_client_mods(cfg: &ServerConfig) -> Result<()> {
    let mods_dir = cfg.mods_dir();
    if !mods_dir.is_dir() { return Ok(()); }

    let mut removed = 0;
    for entry in fs::read_dir(&mods_dir)? {
        let entry = entry?;
        if entry.file_type()?.is_dir() { continue; }
        let name = entry.file_name();
        let name_str = name.to_string_lossy().to_string();
        if !name_str.ends_with(".jar") { continue; }
        let lc = name_str.to_lowercase();
        if FORCE_SKIP_PATTERNS.iter().any(|p| lc.contains(&p.to_lowercase())) {
            log::info!("[strip-client] removing {}", name_str);
            let _ = fs::remove_file(entry.path());
            removed += 1;
        }
    }
    if removed > 0 {
        log::info!("[strip-client] removed {removed} client-only jar(s)");
    } else {
        log::debug!("[strip-client] no client-only jars present");
    }
    Ok(())
}

// =============================================================================
// What this server needs, and what is on disk
// =============================================================================

/// Must a server have this mod's jar? Not a client-side one, not one the
/// launcher strips or removes by name on every start.
fn required(m: &PackwizMod) -> bool {
    m.side != Side::Client && !m.is_force_skipped() && deny_pattern(&m.filename).is_none()
}

/// The deny-list pattern this jar name matches, if any.
fn deny_pattern(filename: &str) -> Option<&'static str> {
    let lower = filename.to_lowercase();
    DENY_LIST_PATTERNS.iter().copied().find(|p| lower.contains(*p))
}

/// The mods of `mods/.index` this server must have, by file name. Empty when
/// the index is not there or cannot be read: nobody can say then what is
/// missing, so nothing is.
pub(crate) fn required_mods(cfg: &ServerConfig) -> Vec<PackwizMod> {
    let mut mods = match packwiz::parse_index(&cfg.mods_index()) {
        Ok(mods) => mods,
        Err(e) => {
            log::warn!("[mods] mods/.index could not be read ({e:#}): which jars belong here is unknown");
            return Vec::new();
        }
    };
    mods.retain(required);
    mods.sort_by(|a, b| a.filename.cmp(&b.filename));
    mods
}

/// A jar name as the file system compares it.
fn name_key(filename: &str) -> String {
    if cfg!(any(windows, target_os = "macos")) { filename.to_lowercase() } else { filename.to_string() }
}

/// Is this jar in `mods/`? An empty file is not a jar.
fn on_disk(cfg: &ServerConfig, filename: &str) -> bool {
    fs::metadata(cfg.mods_dir().join(filename)).is_ok_and(|m| m.is_file() && m.len() > 0)
}

/// Names the pack knows (the index, the manifest, the fallback list), as
/// [`name_key`]s: none of them is ever an "older jar" of something else.
fn known_names(cfg: &ServerConfig, manifest: &HashMap<String, String>) -> HashSet<String> {
    let indexed = packwiz::parse_index(&cfg.mods_index()).unwrap_or_default();
    indexed.iter().map(|m| name_key(&m.filename))
        .chain(manifest.keys().map(|n| name_key(n)))
        .chain(CUSTOM_JARS.iter().map(|n| name_key(n)))
        .collect()
}

/// Jars on disk that are an older (or other) version of the mod `filename` is.
fn older_jars(jars: &[String], known: &HashSet<String>, filename: &str) -> Vec<String> {
    jars.iter()
        .filter(|j| !known.contains(&name_key(j)) && packwiz::same_mod(j, filename))
        .cloned()
        .collect()
}

// =============================================================================
// update_mods — diff TOML allowlist vs disk
// =============================================================================
//
// A mod's older jar goes only once its new one is on disk and has the digest
// the metafile names. Until 2026-12-28 the old jar was deleted first and the
// download only logged when it failed, so a CDN hiccup at a restart started the
// world without the mod, and a world loaded without a mod drops its blocks and
// items for good.

/// Pauses before the extra rounds for a mod that has no jar at all. A start
/// without one is refused ([`start_guard`]), so a short outage is worth
/// waiting out here.
const RETRY_BACKOFF: &[Duration] = &[Duration::from_secs(10), Duration::from_secs(30), Duration::from_secs(60)];
/// No new round is begun after this long: slow timeouts add up, and the
/// launcher's own retry (a whole new start) is next.
const RETRY_BUDGET: Duration = Duration::from_secs(5 * 60);

pub fn update_mods(cfg: &ServerConfig) -> Result<()> {
    update_mods_with(cfg, ModSyncOpts::live())
}

pub fn update_mods_with(cfg: &ServerConfig, opts: ModSyncOpts) -> Result<()> {
    update_mods_retrying(cfg, opts, RETRY_BACKOFF)
}

fn update_mods_retrying(cfg: &ServerConfig, opts: ModSyncOpts, backoff: &[Duration]) -> Result<()> {
    if !cfg.mods_index().is_dir() {
        log::debug!("[update] mods/.index missing -- skip");
        return Ok(());
    }
    let expected = required_mods(cfg);
    log::info!("[update] {} server-side mods expected", expected.len());

    let manifest = load_custom_jar_hashes(&cfg.custom_jars_manifest());
    let known = known_names(cfg, &manifest);
    let existing = list_jars(&cfg.mods_dir())?;
    let (present, mut waiting): (Vec<&PackwizMod>, Vec<&PackwizMod>) =
        expected.iter().partition(|m| on_disk(cfg, &m.filename));

    let superseded: HashSet<String> =
        waiting.iter().flat_map(|m| older_jars(&existing, &known, &m.filename)).collect();
    let orphans: Vec<&String> = existing.iter()
        .filter(|j| !known.contains(&name_key(j)) && !superseded.contains(*j))
        .collect();
    log::info!(
        "[update] up-to-date: {}, to-download: {}, to-remove: {}, orphans: {}",
        present.len(), waiting.len(), superseded.len(), orphans.len()
    );
    if !orphans.is_empty() {
        log::warn!("[update] orphaned jars (no TOML, not custom):");
        for o in orphans.iter().take(20) {
            log::warn!("[update]   ? {o}");
        }
        if orphans.len() > 20 {
            log::warn!("[update]   ... and {} more", orphans.len() - 20);
        }
        log::warn!("[update] run 'icraft cleanup-jars' to remove these");
    }

    if waiting.is_empty() {
        log::info!("[update] all mods up to date");
        return Ok(());
    }
    if opts.dry_run {
        for m in &waiting { log::info!("[update] DRY-RUN would download: {}", m.filename); }
        for old in &superseded { log::info!("[update] DRY-RUN would then remove: {old}"); }
        return Ok(());
    }

    let begun = Instant::now();
    let mut downloaded = 0usize;
    let mut removed = 0usize;
    for round in 0..=backoff.len() {
        let mut still = Vec::new();
        for m in waiting {
            if !download(cfg, m) {
                still.push(m);
                continue;
            }
            downloaded += 1;
            for old in older_jars(&existing, &known, &m.filename) {
                match fs::remove_file(cfg.mods_dir().join(&old)) {
                    Ok(()) => { removed += 1; log::info!("[update] REMOVED: {old} (replaced by {})", m.filename); }
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                    Err(e) => log::warn!("[update] {old} could not be removed: {e} (replaced by {})", m.filename),
                }
            }
        }
        waiting = still;
        // Only a mod with no jar at all is worth waiting for, and only one that
        // can be downloaded from here.
        let stuck = waiting.iter()
            .filter(|m| !m.download_urls().is_empty() && older_jars(&existing, &known, &m.filename).is_empty())
            .count();
        let Some(pause) = backoff.get(round).filter(|_| stuck > 0 && begun.elapsed() < RETRY_BUDGET) else { break };
        log::warn!("[update] {stuck} mod(s) have no jar at all: trying again in {} s", pause.as_secs());
        if !wait(*pause) { break }
    }

    log::info!("[update] summary: downloaded={downloaded}, removed={removed}, failed={}", waiting.len());
    for m in &waiting {
        match older_jars(&existing, &known, &m.filename).as_slice() {
            [] => log::error!("[update] !!! {} is MISSING and could not be downloaded", m.filename),
            old => log::error!("[update] !!! {} could not be downloaded: the older {} stays in use", m.filename, old.join(", ")),
        }
    }
    Ok(())
}

/// Wait out `pause`; `false` as soon as this launcher is closing.
fn wait(pause: Duration) -> bool {
    let end = Instant::now() + pause;
    while Instant::now() < end {
        if crate::run::launches_closed().is_some() { return false; }
        std::thread::sleep(Duration::from_millis(250).min(pause));
    }
    crate::run::launches_closed().is_none()
}

/// Download one mod's jar, checked against its metafile, into `mods/`. `false`
/// (and nothing changed on disk) when that failed.
fn download(cfg: &ServerConfig, m: &PackwizMod) -> bool {
    let urls = m.download_urls();
    if urls.is_empty() {
        log::warn!("[update]   SKIP (no URL): {}", m.filename);
        return false;
    }
    let expected = m.expected_hash();
    if expected.is_none() {
        log::warn!("[update]   {}: the metafile has no digest this launcher can check ({}); size check only",
            m.filename, m.hash_format.as_deref().unwrap_or("none"));
    }
    match http::fetch_with_fallbacks(&urls, &cfg.mods_dir().join(&m.filename), USER_AGENT, 2, expected.as_ref()) {
        Ok((url, bytes)) => {
            log::info!("[update]   downloaded: {} ({} bytes from {})", m.filename, bytes, host_of(&url));
            true
        }
        Err(e) => {
            log::warn!("[update]   FAILED: {} -- {e:#}", m.filename);
            false
        }
    }
}

// =============================================================================
// start_guard — no start with a mod missing
// =============================================================================

/// Why a start was refused: mods of the pack without a jar. A type of its own
/// so the launcher's restart loop can tell it from a crash: the cause is a
/// download, and trying again later is the cure.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MissingMods(pub String);

impl std::fmt::Display for MissingMods {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "the server was not started: {}", self.0)
    }
}

impl std::error::Error for MissingMods {}

/// Before every JVM start, in the launch gate (`run::run_jvm`): `Err` means do
/// not start. Refused is only a start in which a server-side mod of
/// `mods/.index` has no jar in `mods/` at all, the pack's own jars included
/// (each has a metafile there). A mod whose older jar is still there starts
/// with that one, with a warning. A server without an index, with an index
/// that cannot be read, or with nothing in it starts as before. The reason is
/// left where the other refusals are (`overrides::REFUSED_FILE`).
pub fn start_guard(cfg: &ServerConfig) -> Result<(), MissingMods> {
    let missing = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| missing_mods(cfg))).unwrap_or_else(|_| {
        log::error!("[mods] checking that every mod is there panicked: starting without that check");
        Vec::new()
    });
    if missing.is_empty() {
        return Ok(());
    }
    const SHOWN: usize = 10;
    let mut names = missing[..missing.len().min(SHOWN)].join(", ");
    if missing.len() > SHOWN {
        names.push_str(&format!(" and {} more", missing.len() - SHOWN));
    }
    let why = format!(
        "{} mod(s) of the pack have no jar in mods/: {names}. A world started without a mod loses that mod's blocks and \
         items. Every start (Cycle) tries the download again; a jar put into mods/ by hand under that name works too",
        missing.len()
    );
    log::error!("[mods] !!! THE SERVER IS NOT STARTED: {why}");
    crate::world_lock::leave_refusal(cfg, &why);
    Err(MissingMods(why))
}

/// The required mods with no jar on disk, not even an older one.
fn missing_mods(cfg: &ServerConfig) -> Vec<String> {
    if !cfg.mods_index().is_dir() {
        log::warn!("[mods] mods/.index is not there: whether every mod is present cannot be checked");
        return Vec::new();
    }
    let needed = required_mods(cfg);
    if needed.is_empty() {
        log::warn!("[mods] mods/.index names no mod: whether every mod is present cannot be checked");
        return Vec::new();
    }
    let absent: Vec<&PackwizMod> = needed.iter().filter(|m| !on_disk(cfg, &m.filename)).collect();
    if absent.is_empty() {
        log::info!("[mods] all {} mods are in mods/", needed.len());
        return Vec::new();
    }
    let jars = match list_jars(&cfg.mods_dir()) {
        Ok(jars) => jars,
        Err(e) => {
            log::warn!("[mods] mods/ could not be listed ({e:#}): whether every mod is present cannot be checked");
            return Vec::new();
        }
    };
    let known = known_names(cfg, &load_custom_jar_hashes(&cfg.custom_jars_manifest()));
    let mut missing = Vec::new();
    for m in absent {
        match older_jars(&jars, &known, &m.filename).as_slice() {
            [] => missing.push(m.filename.clone()),
            old => log::error!("[mods] !!! starting with the older {}: {} is not there", old.join(", "), m.filename),
        }
    }
    missing
}

// =============================================================================
// cleanup_stale_jars — manifest-aware allowlist enforcement
// =============================================================================
//
// Faithful port of the four-layer hygiene in `cleanup_stale_jars.ps1`. The
// server runs THIS (Rust serve()), never the PS1, so any layer left out is a
// gap only the (un-run) PS1 would have caught. Pre-2026-06-19 the Rust port did
// Layer 3 only — it was manifest-BLIND, so a rebuilt same-filename custom jar
// (e.g. `iridescent_tetra_expansion-1.0.0.jar` with new registrations but the
// old version string) was never detected, and a Cycle re-launched the drifted
// jar. That is the "STALE" finding verify-server.ps1 reports.
//
//   Layer 1 — DENY-LIST   : substring force-remove (retired mods). Highest prio.
//   Layer 2 — HASH-VERIFY : a jar whose name is in the manifest but whose
//                           SHA-256 differs is REPORTED. The replacing is
//                           `sync::verify_custom_jars`' job, which has the
//                           right bytes in hand when it does it; a jar that got
//                           here was not replaced (offline), and it stays: an
//                           older build is better than none. Only a file that is
//                           no jar at all (cut short) is removed.
//   Layer 2.5 MANIFEST-KEEP: every manifest jar name is an "expected" entry, so
//                           a hash-matching custom jar is kept even if its
//                           packwiz/$customJars entry was missed on this distro.
//   Layer 3 — ALLOWLIST   : a jar not in packwiz .pw.toml AND not in the
//                           manifest AND not in the CUSTOM_JARS fallback is
//                           removed as stale. Held while a mod is missing: the
//                           jar may be that mod's older version.
//
// FAIL-KEEP: a missing/unparseable manifest skips Layers 2 + 2.5 only; deny-list
// + packwiz markers + the CUSTOM_JARS fallback still run, so a manifest-less box
// never purges a known custom jar.

pub fn cleanup_stale_jars(cfg: &ServerConfig) -> Result<()> {
    cleanup_stale_jars_with(cfg, ModSyncOpts::live())
}

pub fn cleanup_stale_jars_with(cfg: &ServerConfig, opts: ModSyncOpts) -> Result<()> {
    let index = cfg.mods_index();
    if !index.is_dir() {
        log::warn!("[cleanup] mods/.index not found -- skipping");
        return Ok(());
    }

    let toml_count = match packwiz::parse_index(&index) {
        Ok(mods) if !mods.is_empty() => mods.len(),
        Ok(_) => {
            log::warn!("[cleanup] mods/.index names no mod -- skipping");
            return Ok(());
        }
        Err(e) => {
            log::warn!("[cleanup] mods/.index could not be read ({e:#}) -- skipping");
            return Ok(());
        }
    };

    // Layer 2 / 2.5: load the manifest (keep-authority + hash source). Missing
    // or unparseable -> FAIL-KEEP (no hash-verify, no manifest-keep; fall back
    // to packwiz + CUSTOM_JARS).
    let manifest = load_custom_jar_hashes(&cfg.custom_jars_manifest());
    let manifest_count = manifest.len();
    // CUSTOM_JARS fallback included (manifest-missing / non-manifest jars).
    let allowed = known_names(cfg, &manifest);
    let hashes: HashMap<String, &String> = manifest.iter().map(|(name, sha)| (name_key(name), sha)).collect();

    // Mods whose new jar is not there (a download that failed): an older jar of
    // one is all this server has of it.
    let jars = list_jars(&cfg.mods_dir())?;
    let missing: Vec<String> = required_mods(cfg).into_iter().map(|m| m.filename).filter(|f| !on_disk(cfg, f)).collect();
    let unmatched = missing.iter().find(|f| older_jars(&jars, &allowed, f).is_empty());

    log::info!(
        "[cleanup] {} packwiz + {} manifest + {} fallback = {} expected | {} hashed | {} deny-patterns",
        toml_count, manifest_count, CUSTOM_JARS.len(), allowed.len(),
        manifest_count, DENY_LIST_PATTERNS.len()
    );

    let mut kept = 0usize;
    let mut denied = 0usize;
    let mut drifted = 0usize;
    let mut stale = 0usize;
    let mut held = 0usize;
    for entry in fs::read_dir(cfg.mods_dir())? {
        let entry = entry?;
        if entry.file_type()?.is_dir() { continue; }
        let name = entry.file_name();
        let name_str = name.to_string_lossy().to_string();
        if !name_str.ends_with(".jar") { continue; }
        let path = entry.path();

        // --- Layer 1: DENY-LIST (substring, case-insensitive, highest prio) ---
        if let Some(pat) = deny_pattern(&name_str) {
            if opts.dry_run {
                log::warn!("[cleanup] DRY-RUN would DENY-remove: {name_str} (matched '{pat}')");
            } else {
                log::warn!("[cleanup] DENY-LIST removing: {name_str} (matched '{pat}')");
                let _ = fs::remove_file(&path);
            }
            denied += 1;
            continue;
        }

        // --- Layer 2: HASH-VERIFY custom jars present in the manifest ---
        if let Some(expected_hash) = hashes.get(&name_key(&name_str)) {
            match hash_file(&path, Algorithm::Sha256) {
                Ok(actual) if &actual != *expected_hash => {
                    drifted += 1;
                    let what = format!("{name_str} (local {}.. != manifest {}..)", short16(&actual), short16(expected_hash));
                    if is_zip(&path) {
                        log::error!("[cleanup] !!! HASH MISMATCH: {what}; no checked replacement is at hand, so it stays. The next sync fetches the right one");
                    } else if opts.dry_run {
                        log::warn!("[cleanup] DRY-RUN would remove: {what}; it is not a readable jar");
                    } else {
                        log::error!("[cleanup] !!! HASH MISMATCH, removing: {what}; it is not a readable jar. The next sync fetches the right one");
                        let _ = fs::remove_file(&path);
                    }
                    continue;
                }
                Ok(_) => { /* hash matches — fall through to keep */ }
                Err(e) => {
                    // Can't hash -> don't trust it, but don't delete blindly
                    // either: log and let the allowlist decide (keeps it, since
                    // it's a manifest jar). A re-run after the lock clears will
                    // hash it properly.
                    log::warn!("[cleanup] could not hash {name_str}: {e} (keeping; will re-verify next run)");
                }
            }
        }

        // --- Layer 3: ALLOWLIST or purge (manifest + packwiz + fallback) ---
        if allowed.contains(&name_key(&name_str)) {
            kept += 1;
        } else if let Some(new) = missing.iter().find(|f| packwiz::same_mod(&name_str, f)) {
            log::warn!("[cleanup] kept {name_str}: it is the older jar of {new}, which is not there");
            held += 1;
        } else if let Some(new) = unmatched {
            log::warn!("[cleanup] kept {name_str}, which the pack does not name: {new} is missing, and this may be its older jar");
            held += 1;
        } else if opts.dry_run {
            log::warn!("[cleanup] DRY-RUN would remove stale: {name_str}");
            stale += 1;
        } else {
            log::warn!("[cleanup] removing stale: {name_str}");
            let _ = fs::remove_file(&path);
            stale += 1;
        }
    }

    log::info!("[cleanup] removed {} (deny={denied} stale={stale}); hash mismatch {drifted}; held {held}; kept {kept}", denied + stale);
    // The sync marker stays as it is, a mismatch or not: `sync::verify_custom_jars`
    // checks every custom jar on every sync, also when the marker is current.
    // (Clearing it, as this did until 2026-12-28, only made the next start
    // download the whole repository.)
    Ok(())
}

/// Can this be opened as a jar (a zip with a directory at its end)?
fn is_zip(path: &Path) -> bool {
    fs::File::open(path).is_ok_and(|f| zip::ZipArchive::new(std::io::BufReader::new(f)).is_ok())
}

/// Load `custom_jars_manifest.json` into a `filename -> lowercase sha256` map.
/// FAIL-KEEP semantics: any problem (missing / unreadable / malformed JSON /
/// no `jars` object) returns an EMPTY map and logs, so the caller silently
/// degrades to the packwiz + CUSTOM_JARS allowlist instead of purging customs.
/// Shared with `sync::verify_custom_jars` (the in-place re-fetch repair).
pub(crate) fn load_custom_jar_hashes(path: &Path) -> HashMap<String, String> {
    let mut out = HashMap::new();
    if !path.exists() {
        log::warn!(
            "[cleanup] manifest {} not found -- hash-verify + manifest-keep skipped (deny-list + packwiz + fallback still run)",
            path.display()
        );
        return out;
    }
    let raw = match fs::read_to_string(path) {
        Ok(s) => s,
        Err(e) => {
            log::warn!("[cleanup] manifest unreadable ({e}) -- hash-verify skipped");
            return out;
        }
    };
    let json: serde_json::Value = match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(e) => {
            log::warn!("[cleanup] manifest unparseable ({e}) -- hash-verify skipped");
            return out;
        }
    };
    let Some(jars) = json.get("jars").and_then(|j| j.as_object()) else {
        log::warn!("[cleanup] manifest has no 'jars' object -- hash-verify skipped");
        return out;
    };
    for (name, entry) in jars {
        if let Some(sha) = entry.get("sha256").and_then(|s| s.as_str()) {
            out.insert(name.clone(), sha.to_lowercase());
        }
    }
    out
}

/// First 16 hex chars of a digest, for log lines.
fn short16(s: &str) -> &str {
    if s.len() >= 16 { &s[..16] } else { s }
}

// =============================================================================
// helpers
// =============================================================================

fn list_jars(dir: &Path) -> Result<Vec<String>> {
    if !dir.is_dir() { return Ok(vec![]); }
    let mut out = Vec::new();
    for e in fs::read_dir(dir)? {
        let e = e?;
        if e.file_type()?.is_dir() { continue; }
        let n = e.file_name().to_string_lossy().to_string();
        if n.ends_with(".jar") { out.push(n); }
    }
    out.sort();
    Ok(out)
}

fn host_of(url: &str) -> &str {
    url.strip_prefix("https://").unwrap_or(url)
       .split('/').next().unwrap_or(url)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    fn fixture(name: &str) -> (PathBuf, ServerConfig) {
        let dir = std::env::temp_dir().join(format!("icraft-mods-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("mods").join(".index")).unwrap();
        let cfg = ServerConfig::from_path(&dir);
        (dir, cfg)
    }

    /// A web server on this machine that answers every GET with `status` and
    /// `body`, the first `down` of them with a 503. Returns its address and the
    /// number of requests it has had.
    fn serve_http(status: &'static str, body: Vec<u8>, down: usize) -> (String, Arc<AtomicUsize>) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let at = format!("http://{}", listener.local_addr().unwrap());
        let seen = Arc::new(AtomicUsize::new(0));
        let count = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut s) = stream else { continue };
                let mut request = Vec::new();
                let mut byte = [0u8; 1];
                while !request.ends_with(b"\r\n\r\n") && matches!(s.read(&mut byte), Ok(1)) {
                    request.push(byte[0]);
                }
                let nth = count.fetch_add(1, Ordering::SeqCst);
                let (status, body): (&str, &[u8]) = if nth < down { ("503 Service Unavailable", b"") } else { (status, &body) };
                let _ = write!(s, "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                let _ = s.write_all(body);
            }
        });
        (at, seen)
    }

    /// Stand-in for a jar: big enough for a download, and a real (empty) zip.
    fn jar(tag: &str) -> Vec<u8> {
        let mut bytes = Vec::new();
        {
            let mut zip = zip::ZipWriter::new(std::io::Cursor::new(&mut bytes));
            let stored = zip::write::FileOptions::default().compression_method(zip::CompressionMethod::Stored);
            zip.start_file("tag.txt", stored).unwrap();
            zip.write_all(tag.repeat(2000 / tag.len() + 1).as_bytes()).unwrap();
            zip.finish().unwrap();
        }
        bytes
    }

    fn sha256(bytes: &[u8]) -> String {
        static N: AtomicUsize = AtomicUsize::new(0);
        let p = std::env::temp_dir().join(format!("icraft-mods-sha-{}-{}", std::process::id(), N.fetch_add(1, Ordering::SeqCst)));
        fs::write(&p, bytes).unwrap();
        let sha = hash_file(&p, Algorithm::Sha256).unwrap();
        let _ = fs::remove_file(&p);
        sha
    }

    fn index(cfg: &ServerConfig, slug: &str, filename: &str, side: &str, url: &str, format: &str, hash: &str) {
        fs::write(
            cfg.mods_index().join(format!("{slug}.pw.toml")),
            format!("filename = '{filename}'\nname = '{slug}'\nside = '{side}'\n\n[download]\nhash = '{hash}'\nhash-format = '{format}'\nmode = 'url'\nurl = '{url}'\n"),
        ).unwrap();
    }

    fn put(cfg: &ServerConfig, name: &str, bytes: &[u8]) { fs::write(cfg.mods_dir().join(name), bytes).unwrap(); }
    fn jars(cfg: &ServerConfig) -> Vec<String> { list_jars(&cfg.mods_dir()).unwrap() }
    fn files(cfg: &ServerConfig) -> usize { fs::read_dir(cfg.mods_dir()).unwrap().count() - 1 } // without .index

    fn manifest(cfg: &ServerConfig, entries: &[(&str, &str)]) {
        let jars: serde_json::Map<String, serde_json::Value> =
            entries.iter().map(|(n, sha)| (n.to_string(), serde_json::json!({ "sha256": sha }))).collect();
        fs::write(cfg.custom_jars_manifest(), serde_json::json!({ "jars": jars }).to_string()).unwrap();
    }

    const NO_WAIT: &[Duration] = &[];
    const SHORT: &[Duration] = &[Duration::from_millis(1), Duration::from_millis(1)];

    #[test]
    fn a_new_version_replaces_the_old_jar_once_it_is_checked() {
        let (dir, cfg) = fixture("swap");
        let new = jar("new");
        let (at, _) = serve_http("200 OK", new.clone(), 0);
        index(&cfg, "foo", "foo-1.20.1-2.0.jar", "both", &at, "sha256", &sha256(&new));
        index(&cfg, "bar", "bar-1.0.jar", "both", &at, "sha256", &sha256(&new));
        put(&cfg, "foo-1.20.1-1.0.jar", &jar("old"));
        put(&cfg, "bar-1.0.jar", b"present: not looked at again");
        update_mods_retrying(&cfg, ModSyncOpts::live(), NO_WAIT).unwrap();
        assert_eq!(jars(&cfg), ["bar-1.0.jar", "foo-1.20.1-2.0.jar"]);
        assert_eq!(fs::read(cfg.mods_dir().join("foo-1.20.1-2.0.jar")).unwrap(), new);
        assert_eq!(start_guard(&cfg), Ok(()));
        let _ = fs::remove_dir_all(&dir);
    }

    /// The defect itself (D4): the old jar was deleted, the download failed,
    /// and the server started without the mod.
    #[test]
    fn a_failed_download_keeps_the_old_jar_and_the_start_uses_it() {
        let (dir, cfg) = fixture("keep-old");
        let (at, seen) = serve_http("404 Not Found", Vec::new(), 0);
        index(&cfg, "foo", "foo-1.20.1-2.0.jar", "both", &at, "sha1", &"0".repeat(40));
        put(&cfg, "foo-1.20.1-1.0.jar", &jar("old"));
        put(&cfg, "retired-3.0.jar", &jar("retired"));
        update_mods_retrying(&cfg, ModSyncOpts::live(), &[Duration::from_secs(600)]).unwrap();
        assert!(seen.load(Ordering::SeqCst) >= 2);
        // The cleanup knows it for the older jar of foo, and still drops the other.
        cleanup_stale_jars(&cfg).unwrap();
        assert_eq!(jars(&cfg), ["foo-1.20.1-1.0.jar"]);
        assert_eq!(files(&cfg), 1, "no temporary file left");
        assert_eq!(start_guard(&cfg), Ok(()));
        assert!(!dir.join(crate::overrides::REFUSED_FILE).exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_download_with_the_wrong_digest_is_thrown_away() {
        let (dir, cfg) = fixture("wrong-digest");
        let (at, _) = serve_http("200 OK", jar("an error page, or another file"), 0);
        for (slug, format, len) in [("foo", "sha1", 40), ("bar", "sha256", 64), ("baz", "sha512", 128)] {
            index(&cfg, slug, &format!("{slug}-2.0.jar"), "both", &at, format, &"0".repeat(len));
            put(&cfg, &format!("{slug}-1.0.jar"), &jar("old"));
        }
        update_mods_retrying(&cfg, ModSyncOpts::live(), NO_WAIT).unwrap();
        assert_eq!(jars(&cfg), ["bar-1.0.jar", "baz-1.0.jar", "foo-1.0.jar"]);
        assert_eq!(files(&cfg), 3);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_metafile_without_a_usable_digest_is_checked_by_size() {
        let (dir, cfg) = fixture("no-digest");
        let (at, _) = serve_http("200 OK", jar("x"), 0);
        index(&cfg, "foo", "foo-2.0.jar", "both", &at, "murmur2", "123456");
        let (tiny, _) = serve_http("200 OK", b"tiny".to_vec(), 0);
        index(&cfg, "bar", "bar-2.0.jar", "both", &tiny, "murmur2", "123456");
        update_mods_retrying(&cfg, ModSyncOpts::live(), NO_WAIT).unwrap();
        assert_eq!(jars(&cfg), ["foo-2.0.jar"]);
        let _ = fs::remove_dir_all(&dir);
    }

    /// A mod with no jar at all is tried again before the start is given up;
    /// an outage that ends in the meantime is never seen by anyone.
    #[test]
    fn a_missing_mod_is_retried_and_a_short_outage_is_ridden_out() {
        let (dir, cfg) = fixture("retry");
        let new = jar("new");
        // Two attempts per round: the first round fails, the second succeeds.
        let (at, seen) = serve_http("200 OK", new.clone(), 2);
        index(&cfg, "foo", "foo-2.0.jar", "both", &at, "sha256", &sha256(&new));
        update_mods_retrying(&cfg, ModSyncOpts::live(), SHORT).unwrap();
        assert_eq!(seen.load(Ordering::SeqCst), 3);
        assert_eq!(jars(&cfg), ["foo-2.0.jar"]);
        assert_eq!(start_guard(&cfg), Ok(()));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_mod_with_no_jar_at_all_refuses_the_start_until_it_is_there() {
        let (dir, cfg) = fixture("refuse");
        let (at, seen) = serve_http("500 Internal Server Error", Vec::new(), 0);
        index(&cfg, "foo", "foo-2.0.jar", "both", &at, "sha1", &"0".repeat(40));
        index(&cfg, "bar", "bar-1.0.jar", "server", &at, "sha1", &"0".repeat(40));
        put(&cfg, "bar-1.0.jar", &jar("bar"));
        put(&cfg, "unrecognisable.jar", &jar("maybe foo under another name"));
        update_mods_retrying(&cfg, ModSyncOpts::live(), SHORT).unwrap();
        assert_eq!(seen.load(Ordering::SeqCst), 6, "three rounds of two attempts");
        // Foo's older jar may be the one nobody can place: nothing is purged now.
        cleanup_stale_jars(&cfg).unwrap();
        assert_eq!(jars(&cfg), ["bar-1.0.jar", "unrecognisable.jar"]);

        let refused = start_guard(&cfg).unwrap_err();
        assert!(refused.to_string().starts_with("the server was not started: 1 mod(s)"), "{refused}");
        assert!(refused.0.contains("foo-2.0.jar") && !refused.0.contains("bar-1.0.jar"), "{refused}");
        let marker = fs::read_to_string(dir.join(crate::overrides::REFUSED_FILE)).unwrap();
        assert!(marker.contains("\nrefused_unix=") && marker.contains("\nwhy=1 mod(s) of the pack have no jar"), "{marker}");
        assert_eq!(marker.lines().count(), 4, "the reason is one line: {marker}");

        // An empty file is no jar; a real one, by hand, is enough.
        put(&cfg, "foo-2.0.jar", b"");
        assert!(start_guard(&cfg).is_err());
        put(&cfg, "foo-2.0.jar", &jar("by hand"));
        assert_eq!(start_guard(&cfg), Ok(()));
        // And with nothing missing, the stray jar goes.
        cleanup_stale_jars(&cfg).unwrap();
        assert_eq!(jars(&cfg), ["bar-1.0.jar", "foo-2.0.jar"]);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn mods_a_server_does_not_run_never_refuse_a_start() {
        let (dir, cfg) = fixture("not-required");
        index(&cfg, "here", "here-1.0.jar", "both", "", "sha1", "");
        put(&cfg, "here-1.0.jar", &jar("here"));
        index(&cfg, "hud", "hud-1.0.jar", "client", "", "sha1", "");
        index(&cfg, "embeddium", "embeddium-0.3.31.jar", "both", "", "sha1", "");
        // Removed by name on every start: requiring it would refuse for ever.
        index(&cfg, "fastback", "fastback-1.0.jar", "both", "", "sha1", "");
        assert_eq!(start_guard(&cfg), Ok(()));
        // In the manifest, which is one for all three distros, but not in this
        // server's index.
        manifest(&cfg, &[("mek_walkable_cables-1.0.1.jar", "00")]);
        assert_eq!(start_guard(&cfg), Ok(()));
        // One of the pack's own jars that is in the index is required.
        index(&cfg, "relics", "iridescent_relics-1.0.0.jar", "both", "", "sha256", "");
        assert!(start_guard(&cfg).unwrap_err().0.contains("iridescent_relics-1.0.0.jar"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_index_that_says_nothing_refuses_nothing_and_deletes_nothing() {
        // Empty.
        let (dir, cfg) = fixture("index-empty");
        put(&cfg, "foo-1.0.jar", &jar("foo"));
        assert_eq!(start_guard(&cfg), Ok(()));
        update_mods(&cfg).unwrap();
        cleanup_stale_jars(&cfg).unwrap();
        assert_eq!(jars(&cfg), ["foo-1.0.jar"]);
        // Only files that do not parse.
        fs::write(cfg.mods_index().join("foo.pw.toml"), "\u{0}\u{0} not a metafile").unwrap();
        fs::write(cfg.mods_index().join("bar.pw.toml"), [0xff, 0xfe, 0x00]).unwrap();
        assert_eq!(start_guard(&cfg), Ok(()));
        cleanup_stale_jars(&cfg).unwrap();
        assert_eq!(jars(&cfg), ["foo-1.0.jar"]);
        // Not there.
        fs::remove_dir_all(cfg.mods_index()).unwrap();
        assert_eq!(start_guard(&cfg), Ok(()));
        update_mods(&cfg).unwrap();
        cleanup_stale_jars(&cfg).unwrap();
        assert_eq!(jars(&cfg), ["foo-1.0.jar"]);
        // A file in its place.
        fs::write(cfg.mods_index(), "x").unwrap();
        assert_eq!(start_guard(&cfg), Ok(()));
        assert!(!dir.join(crate::overrides::REFUSED_FILE).exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_drifted_custom_jar_stays_unless_it_is_no_jar() {
        let (dir, cfg) = fixture("drift");
        let (right, older) = (jar("right build"), jar("older build"));
        for name in ["iridescent_a-1.0.0.jar", "iridescent_b-1.0.0.jar", "iridescent_c-1.0.0.jar"] {
            index(&cfg, &name[..12], name, "both", "", "sha256", &sha256(&right));
        }
        let sha = sha256(&right);
        manifest(&cfg, &[("iridescent_a-1.0.0.jar", &sha), ("iridescent_b-1.0.0.jar", &sha), ("iridescent_c-1.0.0.jar", &sha)]);
        fs::write(cfg.last_sha(), "0123456789abcdef0123456789abcdef01234567").unwrap();
        put(&cfg, "iridescent_a-1.0.0.jar", &right);
        put(&cfg, "iridescent_b-1.0.0.jar", &older);
        put(&cfg, "iridescent_c-1.0.0.jar", &right[..right.len() / 2]);
        cleanup_stale_jars_with(&cfg, ModSyncOpts::dry()).unwrap();
        assert_eq!(jars(&cfg).len(), 3);
        cleanup_stale_jars(&cfg).unwrap();
        assert_eq!(jars(&cfg), ["iridescent_a-1.0.0.jar", "iridescent_b-1.0.0.jar"]);
        assert_eq!(fs::read(cfg.mods_dir().join("iridescent_b-1.0.0.jar")).unwrap(), older);
        // No full re-download because of it.
        assert!(cfg.last_sha().exists());
        // The one that was cut short is gone now, so the start waits for it.
        assert!(start_guard(&cfg).unwrap_err().0.contains("iridescent_c-1.0.0.jar"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_dry_run_changes_nothing() {
        let (dir, cfg) = fixture("dry");
        let (at, seen) = serve_http("200 OK", jar("new"), 0);
        index(&cfg, "foo", "foo-2.0.jar", "both", &at, "murmur2", "1");
        put(&cfg, "foo-1.0.jar", &jar("old"));
        update_mods_with(&cfg, ModSyncOpts::dry()).unwrap();
        cleanup_stale_jars_with(&cfg, ModSyncOpts::dry()).unwrap();
        assert_eq!(jars(&cfg), ["foo-1.0.jar"]);
        assert_eq!(seen.load(Ordering::SeqCst), 0);
        let _ = fs::remove_dir_all(&dir);
    }

    /// The real server index of this repo: every mod in it can be required
    /// without a name clash, so no start is refused, and no jar taken for
    /// another mod's older one, because of how a file is called.
    #[test]
    fn the_packs_own_server_index_has_no_two_names_for_one_mod() {
        let index = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../.minecraft/server_distribution/mods/.index");
        if !index.is_dir() { return; } // built outside the pack repo
        let mods = packwiz::parse_index(&index).unwrap();
        assert!(mods.len() > 300, "{}", mods.len());
        for (i, a) in mods.iter().enumerate() {
            assert!(required(a), "{} is in the server index but a server never keeps it", a.filename);
            assert!(a.expected_hash().is_some(), "{} has no digest to check", a.filename);
            for b in &mods[i + 1..] {
                assert!(!packwiz::same_mod(&a.filename, &b.filename), "{} / {}", a.filename, b.filename);
            }
        }
    }
}
