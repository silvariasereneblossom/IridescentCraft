#!/usr/bin/env python3
"""
sync_custom_jar_markers.py -- make our custom jars first-class packwiz mods by
giving each one a real raw-GitHub [download] url + sha256 in its .pw.toml, across
all 3 distro indexes. Custom jars used to ship as empty-url "presence markers"
(or no marker at all), which packwiz / PrismLauncher-"Update" can't fetch and
will actively delete -> the recurring "client is missing iridescent_* mods"
tester failure. Since the modpack repo is PUBLIC, download_mods.ps1 (and any
packwiz consumer) can now fetch them by URL like any other mod.

IDEMPOTENT + sha-from-disk: re-run after EVERY custom-jar rebuild so the marker
hash tracks the new jar content (wire into the custom-jar-release flow alongside
regen_custom_jars_manifest.ps1). Only touches the jars in JARS below; leaves
genuinely-upstream markers (tetra, unpatched modrinth/CF mods) alone.

WHICH FILE (since 2026-12-28): the jars are those of custom_jars_manifest.json; a
line of JARS is found by the jar's name WITHOUT its version, so a build under a new
file name updates the marker the old one had (before, the renamed jar was not in
JARS, was skipped, and the exit code was 0). Exit 1 when a manifest jar has no line
in JARS and is not on UPSTREAM, or is missing from a distro its side says it is in.

PATCHED THIRD-PARTY JARS (ars_nouveau, Patchouli, class-artifacts) are ALSO in
JARS even though an upstream CDN exists: we ship a BYTECODE-PATCHED variant whose
committed copy diverges from upstream, so the marker MUST point at our raw-GitHub
copy + carry the patched jar's hash. If it pointed at the upstream Modrinth/CF
URL, a hash-verifying consumer (packwiz-installer) would re-download the UNPATCHED
upstream over our patched jar (or fail hash-verify). The bespoke download_mods.ps1
masked this -- it only fetches jars ABSENT by name and never hash-verifies, and
install.ps1 pre-copies the committed jars -- so the wrong markers never bit until
the packwiz-installer cutover. See memory: packwiz-installer-cutover-preconditions.

Usage:  python3 dev/sync_custom_jar_markers.py   (run from the .minecraft dir or anywhere)
"""
import argparse
import hashlib
import json
import os
import re
import sys

REPO_RAW = "https://raw.githubusercontent.com/silvariasereneblossom/IridescentCraft/main/.minecraft"

# .minecraft root (this file lives in .minecraft/dev/); --repo says another one
MC = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# distro key -> (mods dir relative to MC, url path segment relative to .minecraft)
DISTROS = {
    "root":   ("mods",                          "mods"),
    "server": ("server_distribution/mods",      "server_distribution/mods"),
    "client": ("distribution/client/mods",      "distribution/client/mods"),
}

# jar filename -> (pw.toml basename, display name, side)
# The jars we build/host ourselves (iridescent_* + forks) OR ship a patched
# variant of (the PATCHED block at the end). For all of these our raw-GitHub
# copy is authoritative, so the marker is url-mode raw-GitHub + the on-disk hash.
JARS = {
    "iridescent_grand_compass-1.0.0.jar":            ("iridescent-grand-compass.pw.toml",   "Iridescent Grand Compass",        "both"),
    "iridescent_origins-1.0.0.jar":                  ("iridescent-origins.pw.toml",         "Iridescent Origins",              "both"),
    "iridescent_relics-1.0.0.jar":                   ("iridescent-relics.pw.toml",          "Iridescent Relics",               "both"),
    "iridescent_biomes-1.0.0.jar":                   ("iridescent-biomes.pw.toml",          "Iridescent Biomes",               "both"),
    "iridescent_codex_data.jar":                     ("iridescent-codex.pw.toml",           "Iridescent Codex",                "both"),
    "iridescent_difficulty-0.1.0.jar":               ("iridescent-difficulty.pw.toml",      "Iridescent Difficulty",           "both"),
    "iridescent_durability_clamp-0.1.0.jar":         ("iridescent-durability-clamp.pw.toml","Iridescent Durability Clamp",     "both"),
    "iridescent_tetra_expansion-1.0.0.jar":          ("iridescent-tetra-expansion.pw.toml", "Iridescent Tetra Expansion",      "both"),
    "justlevelingfork-1.2.1-iridescent.1.jar":       ("justlevelingfork.pw.toml",           "Just Leveling Fork (Iridescent)", "both"),
    "linearxp-1.0.0-iridescent.1.jar":               ("linear-experience.pw.toml",          "Linear Experience (Iridescent)",  "both"),
    "lovely_sparkle_pieces-0.1.0.0-iridescent.2.jar":("iridescent-lovely-pieces.pw.toml",   "Iridescent Lovely Pieces",        "both"),
    # client-only (absent from server_distribution -- see docket #73)
    "mek_walkable_cables-1.0.1.jar":                 ("mek-walkable-cables.pw.toml",        "Walkable Mekanism Cables",        "client"),
    # PATCHED third-party jars -- committed (patched) copy is authoritative; the
    # marker must point at our raw-GitHub copy, NOT the upstream Modrinth/CF URL,
    # or packwiz-installer would re-fetch the unpatched upstream. (See header.)
    "ars_nouveau-1.20.1-4.12.7-all.jar":             ("ars-nouveau.pw.toml",                "Ars Nouveau",                     "both"),
    "Patchouli-1.20.1-85-FORGE.jar":                 ("patchouli.pw.toml",                  "Patchouli",                       "both"),
    "class-artifacts-forge-2.0.5.jar":               ("rpg-class-artifacts.pw.toml",        "Epic RPG: Class Artifacts",       "both"),
}

# Committed jars whose marker stays the upstream one: the bytes are upstream's, so the
# CurseForge / Modrinth download and its hash are right as they are.
UPSTREAM = {"offlineskins"}


def stem(jar):
    """iridescent_relics-1.0.1.jar -> iridescent_relics (the same rule as regen_custom_jars_manifest.ps1)"""
    return re.sub(r"-v?\d.*$", "", re.sub(r"\.jar$", "", jar)).lower()


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def find_existing_pw(index_dir, jar):
    """The basename of the pw.toml that names this jar, or an older build of it that this
    repository hosts (a marker is one per mod, not one per build); None when there is none."""
    if not os.path.isdir(index_dir):
        return None
    older = None
    for fn in sorted(os.listdir(index_dir)):
        if not fn.endswith(".pw.toml"):
            continue
        try:
            txt = open(os.path.join(index_dir, fn), encoding="utf-8").read()
        except OSError:
            continue
        m = re.search(r"^filename\s*=\s*['\"](.+?)['\"]\s*$", txt, re.M)
        if not m:
            continue
        if m.group(1) == jar:
            return fn
        if stem(m.group(1)) == stem(jar) and REPO_RAW.rsplit("/", 2)[0] in txt:
            older = fn
    return older


def marker(jar, name, side, url, digest):
    return (
        "filename = '%s'\n"
        "name = '%s'\n"
        "side = '%s'\n\n"
        "[download]\n"
        "hash = '%s'\n"
        "hash-format = 'sha256'\n"
        "mode = 'url'\n"
        "url = '%s'\n"
    ) % (jar, name, side, digest, url)


def main():
    ap = argparse.ArgumentParser(description="Point the custom jars' index markers at the committed copies.")
    ap.add_argument("--repo", default=MC, help="the .minecraft folder (default: this repo's)")
    mc = os.path.abspath(ap.parse_args().repo)
    with open(os.path.join(mc, "custom_jars_manifest.json"), encoding="utf-8-sig") as f:
        jars = sorted(json.load(f)["jars"])
    by_stem = {stem(k): v for k, v in JARS.items()}
    wrote = created = skipped = 0
    problems = ["%s is in custom_jars_manifest.json and has no line in JARS (nor in UPSTREAM) of %s: add one"
                % (j, os.path.basename(__file__)) for j in jars if stem(j) not in by_stem and stem(j) not in UPSTREAM]
    for dkey, (mods_rel, url_seg) in DISTROS.items():
        mods_dir = os.path.join(mc, mods_rel)
        index_dir = os.path.join(mods_dir, ".index")
        os.makedirs(index_dir, exist_ok=True)
        for jar in jars:
            if stem(jar) not in by_stem:
                continue
            pw_default, name, side = by_stem[stem(jar)]
            if side == "client" and dkey == "server":
                skipped += 1        # mek_walkable_cables is not in the server distro
                continue
            jar_path = os.path.join(mods_dir, jar)
            if not os.path.isfile(jar_path):
                problems.append("%s is not in %s: the marker there still names what was there before" % (jar, mods_rel))
                continue
            digest = sha256(jar_path)
            url = "%s/%s/%s" % (REPO_RAW, url_seg, jar)
            existing = find_existing_pw(index_dir, jar)
            pw_name = existing or pw_default
            pw_path = os.path.join(index_dir, pw_name)
            is_new = not os.path.exists(pw_path)
            with open(pw_path, "w", encoding="utf-8", newline="\n") as f:
                f.write(marker(jar, name, side, url, digest))
            if is_new:
                created += 1
                print("  + CREATE %-22s %s  (%s)" % (dkey, pw_name, digest[:10]))
            else:
                wrote += 1
                print("  ~ update %-22s %s  (%s)" % (dkey, pw_name, digest[:10]))
    print("Done. updated=%d created=%d skipped(other side)=%d" % (wrote, created, skipped))
    for p in problems:
        print("ERROR: " + p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
