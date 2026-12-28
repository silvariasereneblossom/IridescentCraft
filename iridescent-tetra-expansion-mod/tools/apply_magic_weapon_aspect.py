#!/usr/bin/env python3
"""Apply the icraft_magic_weapon Tetra ItemAspect (tier 2 -> max-level enchants)
to every variant of the mage-kit modules, so the magic-weapon enchants
(MagicWeaponCategory) are applicable at the Tetra workbench (BookEnchantSchematic
-> acceptsEnchantment -> isApplicableForAspects matches by category identity vs
the aspect's registered rules; mapping registered in MagicWeaponCategory.
registerTetraAspect). Aspect-ONLY -- does NOT touch magicCapacity (that's a
material-driven multiplier; Ship A learned that the hard way).

Scope since 2026-12-28: only modules whose enchants something reads.
  - wand handle and Ars tome front cover: icraft_magic_weapon (all of them; the
    readers look at the hands)
  - Iron's book front cover: icraft_spell_book (Mana Capacity, Mana Flow,
    Attunement; the book works from its Curios slot)
Mage armor (runed_*/vestment_*) carried the aspect before and took enchants that
did nothing. The minor slots of the wand and the books must not carry it: their
modules are major modules since they hone, and would hold a second set.

gen_per_material_variants.py emits the same aspects for new cover variants.

Idempotent. Run from the mod root (iridescent-tetra-expansion-mod/).
"""
import json, os

MODS = "src/main/resources/data/tetra/modules"
TARGETS = {
    "wand/basic_handle": {"icraft_magic_weapon": 2},
    "ars_book/front_cover": {"icraft_magic_weapon": 2},
    "iss_book/front_cover": {"icraft_spell_book": 2},
}

for rel, ASPECT in TARGETS.items():
    p = os.path.join(MODS, rel + ".json")
    with open(p, encoding="utf-8") as f:
        d = json.load(f)
    n = 0
    for v in d.get("variants", []):
        v["aspects"] = dict(ASPECT)
        n += 1
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        json.dump(d, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"{rel}: aspect on {n} variants")
