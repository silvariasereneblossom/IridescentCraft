#!/usr/bin/env python3
"""
datapacks_test.py -- does datapacks.py check still refuse what it exists to refuse?

    python -I .minecraft/dev/datapacks_test.py

Builds a small pack-shaped tree in a temp folder (one source folder and its zip, the listed
exceptions, the load-order files of the three distros), changes one thing at a time and runs the
real tool on it. Nothing in the repo is touched. Exit 0 when every case behaves.
"""
import contextlib
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("datapacks", os.path.join(HERE, "datapacks.py"))
dp = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(dp)

PACK = {"pack.mcmeta": b'{"pack":{}}\r\n', "data/a/recipes/x.json": b'{\r\n "a": 1\r\n}\r\n', "data/a/structures/s.nbt": b"\x0a\x00\r\n\x01"}


def write(root, rel, data):
    p = os.path.join(root, *rel.split("/"))
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "wb") as f:
        f.write(data)


def zip_of(root, rel, files):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for k, v in files.items():
            z.writestr(k, v)
    write(root, rel, buf.getvalue())


def order(root, rel, kind, names):
    write(root, rel + "config/paxi/%s_load_order.json" % kind, json.dumps({"loadOrder": names}).encode())


def tree():
    root = tempfile.mkdtemp(prefix="datapacks-test-")
    for k, v in PACK.items():
        write(root, "datapack_sources/icraft_t/" + k, v)
    for d in dp.SOURCE_WITHOUT_ZIP:
        write(root, "datapack_sources/%s/pack.mcmeta" % d, b"{}")
    # as a zip built from an LF checkout: text differs in its line endings only
    lf = {k: (v if b"\0" in v else v.replace(b"\r\n", b"\n")) for k, v in PACK.items()}
    for rel in ("", "server_distribution/", "distribution/client/"):
        zip_of(root, rel + "config/paxi/datapacks/icraft_t.zip", lf)
        for f in dp.ZIP_WITHOUT_SOURCE:
            zip_of(root, rel + "config/paxi/datapacks/" + f, {"pack.mcmeta": b"{}"})
        order(root, rel, "datapack", ["icraft_t.zip"])
        order(root, rel, "resourcepack", [])
    return root


bad = 0


def case(name, want, text, change=None):
    global bad
    root = tree()
    try:
        if change:
            change(root)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = dp.check(root)
        ok = rc == want and text in out.getvalue()
        bad += not ok
        print("%s  %s%s" % ("ok  " if ok else "FAIL", name, "" if ok else "\n      exit %s, wanted %s and %r in:\n%s" % (rc, want, text, out.getvalue())))
    finally:
        shutil.rmtree(root, ignore_errors=True)


Z = "config/paxi/datapacks/"
case("a clean tree passes, and line endings do not count", 0, "OK - 1 zips equal their source")
case("a source file edited, zip not rebuilt", 1, "differ in 1 file(s): data/a/recipes/x.json",
     lambda r: write(r, "datapack_sources/icraft_t/data/a/recipes/x.json", b'{ "a": 2 }'))
case("a source file added, zip not rebuilt", 1, "lacks 1 file(s)", lambda r: write(r, "datapack_sources/icraft_t/data/a/new.json", b"{}"))
case("a source file deleted, zip not rebuilt", 1, "holds 1 file(s)",
     lambda r: os.remove(os.path.join(r, "datapack_sources", "icraft_t", "data", "a", "recipes", "x.json")))
case("a binary file that differs in a CR only", 1, "data/a/structures/s.nbt",
     lambda r: write(r, "datapack_sources/icraft_t/data/a/structures/s.nbt", b"\x0a\x00\n\x01"))
case("a source folder with no zip", 1, "NO ZIP   datapack_sources/icraft_new", lambda r: write(r, "datapack_sources/icraft_new/pack.mcmeta", b"{}"))
case("a zip with no source folder", 1, "NO SOURCE   " + Z + "stray.zip", lambda r: zip_of(r, Z + "stray.zip", {"a": b"b"}))
case("a listed exception that left the pack", 1, "is not shipped any more", lambda r: os.remove(os.path.join(r, *(Z + sorted(dp.ZIP_WITHOUT_SOURCE)[0]).split("/"))))
case("a file that is no zip", 1, "BAD ZIP", lambda r: write(r, Z + "icraft_t.zip", b"not a zip"))
case("the server's load order names a pack it does not ship", 1, "server_distribution/config/paxi/datapack_load_order.json names gone.zip",
     lambda r: order(r, "server_distribution/", "datapack", ["icraft_t.zip", "gone.zip"]))
case("a pack that one distro's load order leaves out", 1, "distribution/client: icraft_t.zip is not in datapack_load_order.json",
     lambda r: order(r, "distribution/client/", "datapack", []))
case("a resource pack that is not there", 1, "resourcepack_load_order.json names gone.zip", lambda r: order(r, "", "resourcepack", ["gone.zip"]))
case("a load order that does not parse", 1, "cannot be read", lambda r: write(r, "config/paxi/datapack_load_order.json", b"{ nope"))
case("no source folder at all is not a pass", 2, "could not run", lambda r: shutil.rmtree(os.path.join(r, "datapack_sources")))
print("datapacks_test: %s" % ("all cases behave" if not bad else "%d FAILED" % bad))
sys.exit(1 if bad else 0)
