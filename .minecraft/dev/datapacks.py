#!/usr/bin/env python3
"""
datapacks.py -- are the Paxi datapack zips the pack ships what their sources say?

    python -I .minecraft/dev/datapacks.py check                 # the gate (pre-push hook, CI)
    python -I .minecraft/dev/datapacks.py check --repo <dir>    # another tree's .minecraft folder

The game never reads .minecraft/datapack_sources/: it loads the built zips in
config/paxi/datapacks/. A source edited without rebuilding its zip changes nothing in game and
nothing says so. sync-distros.ps1 holds the three copies of a zip equal to each other, not to
their source. This check fails when

  1. a folder of datapack_sources/ and its zip differ: a file in one only, or other content
     (text is compared without its line endings: the zips are built from CRLF and LF checkouts);
  2. a source folder has no zip, or a zip has no source folder, and neither is on the short list
     below with its reason; or an entry of that list is out of date;
  3. a load-order file (config/paxi/datapack_load_order.json, resourcepack_load_order.json; each of
     the three distros' own) does not parse, names a pack twice, or names one that distro does not
     ship: Paxi skips it without a word;
  4. a zip built from a source folder is missing from datapack_load_order.json: Paxi loads an
     unlisted zip BELOW every listed one, in no defined order.

Reads the repo only; no game, no jars. Exit 0 = clean, 1 = findings, 2 = could not run.
Replaces tools/validate_datapack_references.sh (2026-12-28), which nothing ran.
"""
import argparse
import json
import os
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
SOURCES = "datapack_sources"
ZIPS = "config/paxi/datapacks"
DISTROS = [("main", ""), ("server_distribution", "server_distribution"), ("distribution/client", "distribution/client")]

# Zips with no folder in datapack_sources/. Third-party ones are shipped as they were downloaded.
ZIP_WITHOUT_SOURCE = {
    "ScalingHealth_NoCrystalDrops_AllVanilla.zip": "third-party, shipped as downloaded",
    "Towers_Of_The_Wild_Reworked.zip": "third-party, shipped as downloaded",
    "Towers_Of_The_Wild_Reworked_v4.2.1_Waystone.zip": "third-party, shipped as downloaded",
    "keepinventory_datapack.zip": "added as a ready-made zip; its source was never in the repo",
    "icraft_origins_overrides.zip": "the pack's own, but no source folder is in the repo: the zip is the source",
}
# Folders of datapack_sources/ that are not a Paxi datapack.
SOURCE_WITHOUT_ZIP = {
    "iridescent_codex": "built into mods/iridescent_codex_data.jar; dev/codex/codex.py check compares the two",
    "iridescent_races": "not shipped: there is no zip of it in the pack and nothing loads the folder",
}


def normal(data):
    """Content as compared: line endings do not count in text (no NUL byte)."""
    return data if b"\0" in data else data.replace(b"\r\n", b"\n")


def read_source(folder):
    out = {}
    for base, _dirs, files in os.walk(folder):
        for name in files:
            p = os.path.join(base, name)
            with open(p, "rb") as f:
                out[os.path.relpath(p, folder).replace(os.sep, "/")] = normal(f.read())
    return out


def read_zip(path):
    out = {}
    with zipfile.ZipFile(path) as z:
        for info in z.infolist():
            if info.is_dir():
                continue
            name = info.filename.replace("\\", "/")
            if name in out:
                raise zipfile.BadZipFile("%s is in it twice" % name)
            out[name] = normal(z.read(info))
    return out


def some(names, n=5):
    names = sorted(names)
    return ", ".join(names[:n]) + (" and %d more" % (len(names) - n) if len(names) > n else "")


def compare(name, src, built):
    bad = []
    missing, extra = set(src) - set(built), set(built) - set(src)
    changed = [k for k in src if k in built and src[k] != built[k]]
    if missing:
        bad.append("STALE ZIP   %s.zip lacks %d file(s) of %s/%s: %s" % (name, len(missing), SOURCES, name, some(missing)))
    if extra:
        bad.append("STALE ZIP   %s.zip holds %d file(s) that %s/%s does not have: %s" % (name, len(extra), SOURCES, name, some(extra)))
    if changed:
        bad.append("STALE ZIP   %s.zip and %s/%s differ in %d file(s): %s" % (name, SOURCES, name, len(changed), some(changed)))
    return bad


def check_load_order(mc, label, rel, kind):
    """-> (findings, the listed names)"""
    where = "/".join(x for x in (rel, "config/paxi/%s_load_order.json" % kind) if x)
    path = os.path.join(mc, *where.split("/"))
    try:
        with open(path, encoding="utf-8") as f:
            order = json.load(f)["loadOrder"]
        if not isinstance(order, list) or not all(isinstance(x, str) for x in order):
            raise ValueError("loadOrder is not a list of names")
    except OSError:
        return ["LOAD ORDER   %s is missing" % where], []
    except (ValueError, KeyError, TypeError) as ex:
        return ["LOAD ORDER   %s cannot be read: %r" % (where, ex)], []
    bad = []
    folder = "/".join(x for x in (rel, "config/paxi/%ss" % kind) if x)
    for name in order:
        if not os.path.exists(os.path.join(mc, *folder.split("/"), name)):
            bad.append("LOAD ORDER   %s names %s, which is not in %s" % (where, name, folder))
    twice = sorted({x for x in order if order.count(x) > 1})
    if twice:
        bad.append("LOAD ORDER   %s names %s more than once" % (where, some(twice)))
    return bad, order


def check(mc):
    findings = []
    src_dir, zip_dir = os.path.join(mc, SOURCES), os.path.join(mc, *ZIPS.split("/"))
    for d in (src_dir, zip_dir):
        if not os.path.isdir(d):
            print("[datapacks] could not run: no folder " + d)
            return 2
    sources = sorted(d for d in os.listdir(src_dir) if os.path.isdir(os.path.join(src_dir, d)))
    zips = sorted(f for f in os.listdir(zip_dir) if f.lower().endswith(".zip"))

    equal, orders = 0, {}
    for label, rel in DISTROS:
        for kind in ("datapack", "resourcepack"):
            bad, order = check_load_order(mc, label, rel, kind)
            findings += bad
            orders[(label, kind)] = order

    for name in sources:
        has_zip = name + ".zip" in zips
        if name in SOURCE_WITHOUT_ZIP:
            if has_zip:
                findings.append("LIST   %s is on SOURCE_WITHOUT_ZIP in dev/datapacks.py and has a zip: take it off" % name)
            continue
        if not has_zip:
            findings.append("NO ZIP   %s/%s has no %s/%s.zip: build it, or put the folder on SOURCE_WITHOUT_ZIP "
                            "in dev/datapacks.py with the reason" % (SOURCES, name, ZIPS, name))
            continue
        try:
            bad = compare(name, read_source(os.path.join(src_dir, name)), read_zip(os.path.join(zip_dir, name + ".zip")))
        except zipfile.BadZipFile as ex:
            bad = ["BAD ZIP   %s/%s.zip: %s" % (ZIPS, name, ex)]
        findings += bad
        equal += not bad
        for label, _rel in DISTROS:
            if name + ".zip" not in orders[(label, "datapack")]:
                findings.append("LOAD ORDER   %s: %s.zip is not in datapack_load_order.json (it would load below every "
                                "listed pack, in no defined order)" % (label, name))
    for f in zips:
        if f[:-4] in sources:
            if f in ZIP_WITHOUT_SOURCE:
                findings.append("LIST   %s is on ZIP_WITHOUT_SOURCE in dev/datapacks.py and has a source folder: take it off" % f)
        elif f not in ZIP_WITHOUT_SOURCE:
            findings.append("NO SOURCE   %s/%s has no folder in %s: commit its source, or put it on ZIP_WITHOUT_SOURCE "
                            "in dev/datapacks.py with the reason" % (ZIPS, f, SOURCES))
    for f in sorted(ZIP_WITHOUT_SOURCE):
        if f not in zips:
            findings.append("LIST   %s is on ZIP_WITHOUT_SOURCE in dev/datapacks.py and is not shipped any more: take it off" % f)
    for d in sorted(SOURCE_WITHOUT_ZIP):
        if d not in sources:
            findings.append("LIST   %s is on SOURCE_WITHOUT_ZIP in dev/datapacks.py and the folder is gone: take it off" % d)

    for x in findings:
        print("[datapacks] FAIL   " + x)
    if findings:
        print("[datapacks] FAILED: %d finding(s). A STALE ZIP is rebuilt from its source folder (the pack.mcmeta at the "
              "root of the zip), then copied to the distros: powershell -File .minecraft\\dev\\sync-distros.ps1 -Fix" % len(findings))
        return 1
    print("[datapacks] OK - %d zips equal their source; %d without a source and %d folders without a zip, all on the "
          "list; every load-order entry is shipped (3 distros)" % (equal, len(ZIP_WITHOUT_SOURCE), len(SOURCE_WITHOUT_ZIP)))
    return 0


def main():
    ap = argparse.ArgumentParser(description="The Paxi datapack zips against datapack_sources/ and the load order.")
    ap.add_argument("command", choices=["check"])
    ap.add_argument("--repo", default=os.path.dirname(HERE), help="the .minecraft folder (default: this repo's)")
    args = ap.parse_args()
    return check(os.path.abspath(args.repo))


if __name__ == "__main__":
    sys.exit(main())
