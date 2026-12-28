#!/usr/bin/env python3
"""
Write the exact material list of every module schematic from the module's own
variants.

Why: a schematic that accepts a whole category ("tetra:metal/") accepts every
material ANY installed mod registers in it. Tetranomicon, TetraExtras and the
other addons add about 500; our modules have variants only for the pack's
materials and Tetra's own. An accepted material without a variant is not
refused: Tetra builds the module's FIRST variant (copper, leather, oak) and the
player's ingot is gone (audit finding CB-03, 2026-12-28).

How: tools/schematic_material_intent.json holds what each schematic is meant to
accept, as categories or single refs. This script expands a category to the
module's variants in it and writes that list into the schematic. A category the
module covers with a wildcard variant ("tetra:fabric/") stays a category: every
material in it has a variant by construction.

A new material:  1. add the variant (gen_fill_variant_gaps.py reads the same
intent file, so it still finds the gap)  2. run this script  3. audit_modules.py
(fails on an open category and on a list that is out of date).

Run from anywhere:  python tools/sync_schematic_materials.py [--check]
"""
import json
import sys
from pathlib import Path

MOD_ROOT = Path(__file__).resolve().parent.parent
DATA = MOD_ROOT / 'src/main/resources/data/tetra'
INTENT_FILE = Path(__file__).resolve().parent / 'schematic_material_intent.json'


def load_intent():
    """{schematic path under schematics/: {module key: [category or ref]}}"""
    return json.loads(INTENT_FILE.read_text(encoding='utf-8'))


def variant_refs(module):
    out = []
    for v in module.get('variants', []):
        out += [m for m in v.get('materials', []) if m not in out]
    return out


def expand(entries, refs):
    """The exact list for `entries`, in the module's variant order."""
    out = []
    for entry in entries:
        if not entry.endswith('/') or any(
                r.endswith('/') and entry.startswith(r) for r in refs):
            found = [entry]
        else:
            found = [r for r in refs if r.startswith(entry)]
        out += [r for r in found if r not in out]
    return out


def planned():
    """Yield (path, schematic, outcome, exact list) for every intent entry."""
    for rel, by_module in load_intent().items():
        path = DATA / 'schematics' / (rel + '.json')
        sch = json.loads(path.read_text(encoding='utf-8'))
        for oc in sch['outcomes']:
            key = oc.get('moduleKey')
            if key not in by_module:
                continue
            module = json.loads(
                (DATA / 'modules' / (key + '.json')).read_text(encoding='utf-8'))
            yield path, sch, oc, expand(by_module[key], variant_refs(module))


def main():
    check = '--check' in sys.argv[1:]
    stale = 0
    for path, sch, oc, want in planned():
        if oc['materials'] == want:
            continue
        stale += 1
        print(('OUT OF DATE ' if check else 'wrote ')
              + path.relative_to(DATA).as_posix() + f': {len(want)} materials')
        if not check:
            oc['materials'] = want
            path.write_bytes((json.dumps(sch, indent=2) + '\n').encode('utf-8'))
    print(f'sync_schematic_materials: {stale} schematic(s) '
          + ('out of date' if check else 'written'))
    return 1 if check and stale else 0


if __name__ == '__main__':
    sys.exit(main())
