// =============================================================================
// CROP SEED DROP REDUCTION
// Place in: kubejs/server_scripts/loot/crop_seed_reduction.js
// REQUIRES: LootJS addon
//
// Reduces seed drops from harvested crops to 5% chance.
// Goal: Make farming require dedicated seed acquisition and make scaling
// farms for Biofuel much harder.
//
// Only a FULLY GROWN crop is changed (age 7; beetroots 3). A younger one keeps
// its own drop, the one seed / potato / carrot it was planted with. Until
// 2026-12-28 the rules held at every age: a potato or carrot planted and broken
// at once gave two, and a young wheat or beetroot crop lost its seed 19 times
// in 20 (audit 2026-12-28, F3).
//
// DOES NOT modify grass drops — that's the seed discovery mechanism.
// =============================================================================

LootJS.modifiers(icraft.guard('loot/crop_seed_reduction', 'LootJS.modifiers', event => {

  // =========================================================================
  // WHEAT: Normally drops 0-3 wheat seeds. Reduce to 5% chance of 1 seed.
  // Only targets the wheat crop block, NOT short/tall grass.
  // =========================================================================
  event
    .addBlockLootModifier('minecraft:wheat')
    .matchBlockState('minecraft:wheat', { age: '7' })
    .removeLoot('minecraft:wheat_seeds')
    .addLoot(
      LootEntry.of('minecraft:wheat_seeds')
        .when(c => c.randomChance(0.05))
    )

  // =========================================================================
  // BEETROOTS: Normally drops 0-3 beetroot seeds. Reduce to 5% chance.
  // =========================================================================
  event
    .addBlockLootModifier('minecraft:beetroots')
    .matchBlockState('minecraft:beetroots', { age: '3' })
    .removeLoot('minecraft:beetroot_seeds')
    .addLoot(
      LootEntry.of('minecraft:beetroot_seeds')
        .when(c => c.randomChance(0.05))
    )

  // =========================================================================
  // POTATOES / CARROTS: self-seeded crops -- the replant "seed" IS the crop.
  // Design net yield: 1 guaranteed + 5% extra per harvest.
  //
  // We guarantee TWO, not one, because Quark's Simple Harvest (right-click /
  // hoe harvest, also used by villagers) eats one of the crop's own item from
  // the drops as the replant cost (SimpleHarvestModule.harvestAndReplant:
  // stack.shrink(1) on the block's asItem). With only 1 guaranteed, a
  // right-click harvest netted ZERO 95% of the time (2026-06-12 report).
  // Both harvest modes now net the same: right-click -> 2 drops - 1 replant
  // cost = 1; manual break -> 2 drops - 1 replanted by hand = 1.
  // Wheat/beetroot are unaffected: their seed is a separate item, and Quark
  // only eats a seed when one happens to drop (5%), never the product.
  // =========================================================================
  event
    .addBlockLootModifier('minecraft:potatoes')
    .matchBlockState('minecraft:potatoes', { age: '7' })
    .removeLoot('minecraft:potato')
    .addLoot(LootEntry.of('minecraft:potato'))
    .addLoot(LootEntry.of('minecraft:potato'))
    .addLoot(
      LootEntry.of('minecraft:potato')
        .when(c => c.randomChance(0.05))
    )

  event
    .addBlockLootModifier('minecraft:carrots')
    .matchBlockState('minecraft:carrots', { age: '7' })
    .removeLoot('minecraft:carrot')
    .addLoot(LootEntry.of('minecraft:carrot'))
    .addLoot(LootEntry.of('minecraft:carrot'))
    .addLoot(
      LootEntry.of('minecraft:carrot')
        .when(c => c.randomChance(0.05))
    )

  // =========================================================================
  // MELON: Melons drop melon slices, not seeds directly. But melon stems
  // can drop seeds. Target the stem for seed reduction.
  // =========================================================================
  event
    .addBlockLootModifier('minecraft:attached_melon_stem')
    .removeLoot('minecraft:melon_seeds')
    .addLoot(
      LootEntry.of('minecraft:melon_seeds')
        .when(c => c.randomChance(0.05))
    )

  event
    .addBlockLootModifier('minecraft:melon_stem')
    .removeLoot('minecraft:melon_seeds')
    .addLoot(
      LootEntry.of('minecraft:melon_seeds')
        .when(c => c.randomChance(0.05))
    )

  // =========================================================================
  // PUMPKIN: Same as melon — target the stem for seed drops.
  // =========================================================================
  event
    .addBlockLootModifier('minecraft:attached_pumpkin_stem')
    .removeLoot('minecraft:pumpkin_seeds')
    .addLoot(
      LootEntry.of('minecraft:pumpkin_seeds')
        .when(c => c.randomChance(0.05))
    )

  event
    .addBlockLootModifier('minecraft:pumpkin_stem')
    .removeLoot('minecraft:pumpkin_seeds')
    .addLoot(
      LootEntry.of('minecraft:pumpkin_seeds')
        .when(c => c.randomChance(0.05))
    )

  console.log('[IridescentCraft] Crop seed reduction loaded')
  console.log('  - Wheat/beetroot seeds: 5% drop chance from a grown crop')
  console.log('  - Potato/carrot: 2 guaranteed from a grown crop (1 is the Quark replant cost) + 5% extra')
  console.log('  - Melon/pumpkin stem seeds: 5% drop chance')
  console.log('  - Grass seed drops: UNCHANGED (discovery mechanism)')
}))
