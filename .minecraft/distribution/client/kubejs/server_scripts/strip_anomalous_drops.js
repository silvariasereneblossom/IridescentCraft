// @file kubejs/server_scripts/strip_anomalous_drops.js
// @events none
// =============================================================================
// STRIP ANOMALOUS DROPS -- LivingDropsEvent post-loot-table strip layer
// Place in: kubejs/server_scripts/strip_anomalous_drops.js
// =============================================================================
//
// 2026-05-20: Vanilla spiders are still spawning with infinite regeneration
// (see today's MOBDIAG-SPAWN sample). The 2026-05-10 root-cause fix (kill
// Truly Modular / nucleus_facets) cleaned up the original buff source, but
// the symptom has returned with a different shape (no nucleus:facets tag;
// duration -1 instead of ~100,000,000 ticks). The new buff-source mod is
// unidentified.
//
// loot_overhaul.js already strips diamond / netherite gear + raw mats from
// LootType.ENTITY via a Forge GLM. That GLM runs during loot-table
// generation -- it catches drops routed through the entity's loot table,
// but NOT items added directly via LivingDropsEvent.dropLoot() or similar
// Java-side injection. The 2026-04-24 spider report ("dropped diamond +
// ender_eye, source untraceable via JSON grep") fits the in-code injector
// shape exactly. A LivingDropsEvent listener catches both pathways because
// it fires AFTER the loot table runs and inspects the resulting drop list.
//
// Source of truth for the list: mirrors diag_mob_drops.js FLAGGED_DROP_IDS
// verbatim. Per user choice 2026-05-20: same list, remove + log on catch.
// Note this is BROADER than the existing loot_overhaul.js entity strip;
// it additionally removes enchanted_book + enchanted_golden_apple from
// mob drops. These are diag-flagged as anomalous-on-ordinary-mobs and
// the user opted in to stripping them too (witches dropping books from
// an Apoth-affix-as-drop or mod injector is exactly the leak shape we
// want closed).
//
// Pairs with:
//   server_scripts/diag_mob_drops.js   -- the LivingDeathEvent + 1-tick
//                                         position-scan dump that flagged
//                                         this. Both scripts MUST use the
//                                         same FLAGGED_DROP_IDS list; if
//                                         this script's list drifts from
//                                         the diag's, drops can be stripped
//                                         without being logged.
//   server_scripts/loot/loot_overhaul.js -- the upstream Forge GLM that
//                                           handles loot-table-routed drops.
//
// Memory: feedback_rhino_scoping.md (var X = function() {} inside try)
// =============================================================================

// (IIFE - all KubeJS files of one type share a single Rhino scope; see dev/lint_kubejs_scope.py)
;(function () {
try {
  var ForgeEventRegistry_sad = Java.loadClass('com.iridescentcraft.reforging.event.ForgeEventRegistry')
  var ForgeRegistries_sad = Java.loadClass('net.minecraftforge.registries.ForgeRegistries')

  // Mirrors diag_mob_drops.js FLAGGED_DROP_IDS exactly. Any change here
  // MUST be paired with the corresponding edit in the diag script.
  var FLAGGED_DROP_IDS = {
    'minecraft:diamond':              1,
    'minecraft:diamond_block':        1,
    'minecraft:emerald_block':        1,
    'minecraft:ender_eye':            1,
    'minecraft:netherite_ingot':      1,
    'minecraft:netherite_scrap':      1,
    'minecraft:netherite_block':      1,
    'minecraft:ancient_debris':       1,
    'minecraft:elytra':               1,
    'minecraft:diamond_sword':        1, 'minecraft:diamond_axe':         1,
    'minecraft:diamond_helmet':       1, 'minecraft:diamond_chestplate':  1,
    'minecraft:diamond_leggings':     1, 'minecraft:diamond_boots':       1,
    'minecraft:diamond_pickaxe':      1,
    'minecraft:netherite_sword':      1, 'minecraft:netherite_axe':       1,
    'minecraft:netherite_helmet':     1, 'minecraft:netherite_chestplate': 1,
    'minecraft:netherite_leggings':   1, 'minecraft:netherite_boots':     1,
    'minecraft:enchanted_book':       1, 'minecraft:enchanted_golden_apple': 1
  }

  // The entity's registry id ('ns:path') is read through global.icraft.core.entityId
  // (0_lib_core.js), the one reader of it. Until 2026-10-13 a copy stood here.

  // 2026-12-28 (audit, scripts-loot F4). A drop that is DESIGNED for one entity
  // is kept for it: the three Abyss bosses' enchanted book (levels 20 to 30,
  // 10%, operator ruling 2026-10-11; loot/abyss_boss_loot.js adds a plain book
  // and enchantWithLevels turns it into minecraft:enchanted_book at roll time).
  // This strip deleted it on every kill, so it never dropped. Only the listed
  // item is kept for the listed entity; everything else on the list still goes.
  var DESIGNED_DROPS = {
    'theabyss:elder':            { 'minecraft:enchanted_book': 1 },
    'theabyss:the_roka':         { 'minecraft:enchanted_book': 1 },
    'theabyss:nightblade_boss':  { 'minecraft:enchanted_book': 1 }
  }

  // 2026-12-28 (audit, scripts-loot F7). What a dying entity CARRIED is in the
  // same drop list as its loot (AbstractHorse.dropEquipment and the other
  // inventory drops go through spawnAtLocation, which Forge captures). So a
  // tamed donkey that died with diamonds in its chest lost them here, with one
  // [STRIP-DROP] line in the server log as the only trace. An entity that has
  // an owner, a tamed horse / donkey / mule / llama, and an entity that carries
  // an inventory (allay, villager, piglin, pillager) is left alone: the strip
  // is for what an ordinary wild mob should never drop.
  var OwnableEntity_sad = null, AbstractHorse_sad = null, InventoryCarrier_sad = null
  try {
    OwnableEntity_sad = Java.loadClass('net.minecraft.world.entity.OwnableEntity')
    AbstractHorse_sad = Java.loadClass('net.minecraft.world.entity.animal.horse.AbstractHorse')
    InventoryCarrier_sad = Java.loadClass('net.minecraft.world.entity.npc.InventoryCarrier')
  } catch (e) {
    console.error('[IridescentCraft] strip_anomalous_drops: a class for the carried-items test does not load (' + e +
      '): the strip also deletes what a tamed animal or an inventory mob carried')
  }
  var carriesItsOwn = function (entity) {
    if (OwnableEntity_sad === null || AbstractHorse_sad === null || InventoryCarrier_sad === null) return false
    if (entity instanceof AbstractHorse_sad && entity.isTamed()) return true
    if (entity instanceof OwnableEntity_sad && entity.getOwnerUUID() != null) return true
    return entity instanceof InventoryCarrier_sad
  }

  var handler = function (event) {
      try {
        var entity = event.getEntity()
        if (entity == null) return
        var drops = event.getDrops()
        if (drops == null || drops.isEmpty()) return
        if (carriesItsOwn(entity)) return
        var designed = DESIGNED_DROPS[String(global.icraft.core.entityId(entity))]

        // Iterate by index in reverse so we can remove() safely.
        var removed = []
        for (var i = drops.size() - 1; i >= 0; i--) {
          var itemEntity = drops.get(i)
          if (itemEntity == null) continue
          var stack = itemEntity.getItem()
          if (stack == null || stack.isEmpty()) continue
          var key = ForgeRegistries_sad.ITEMS.getKey(stack.getItem())
          if (key == null) continue
          var idStr = String(key.toString())
          if (FLAGGED_DROP_IDS[idStr] === 1 && !(designed !== undefined && designed[idStr] === 1)) {
            removed.push({ id: idStr, count: stack.getCount() })
            drops.remove(i)
          }
        }

        if (removed.length > 0) {
          var entId = global.icraft.core.entityId(entity)
          // [2026-10-11] Was `entity.position()` + `pos.x` (a Vec3 `.x` read throws
          // an uncatchable NullPointerException) and `entity.level()` (hidden from
          // scripts). The strip above already ran, but this log line never printed
          // and the handler was reported as "threw NullPointerException".
          var posStr = '[' + Math.floor(entity.getX()) + ',' + Math.floor(entity.getY()) + ',' + Math.floor(entity.getZ()) + ']'
          var dim = ''
          try { dim = String(entity.level.dimension) } catch (e) {}
          for (var j = 0; j < removed.length; j++) {
            console.warn('[STRIP-DROP] ' + entId + ' @ ' + dim + ' ' + posStr +
                         ' would have dropped ' + removed[j].count + 'x ' + removed[j].id + ' -- removed')
          }
        }
      } catch (e) {
        // Fail-soft: never let a strip pass crash a mob death
      }
  }

  // Reload-safe via the mod's ForgeEventRegistry (@Mod.EventBusSubscriber owned by
  // the mod) instead of a raw MinecraftForge.EVENT_BUS listener. The registry's
  // onLivingDrops dispatcher is itself pinned to EventPriority.LOWEST, so this still
  // strips LAST -- after Apoth affix drop bonuses / scaling-health additions run.
  ForgeEventRegistry_sad.registerDrops('icraft.strip_anomalous_drops', handler)
  console.log('[IridescentCraft] strip_anomalous_drops loaded (LivingDropsEvent strip layer for ' +
              Object.keys(FLAGGED_DROP_IDS).length + ' flagged item IDs)')
} catch (e) {
  console.warn('[IridescentCraft] strip_anomalous_drops bootstrap FAILED: ' + e)
}
})()
