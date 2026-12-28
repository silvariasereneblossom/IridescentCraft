// =============================================================================
// ISS BOSS FIRST-KILL GUARANTEES — Phase 6F-1
// =============================================================================
// First-kill of certain ISS bosses guarantees a unique themed spell book.
// Subsequent kills fall through to normal loot tables (which include the
// book at lower drop chance, see iss_boss_drops.js).
//
// Tracked per-player via persistentData flag icraft_fk2_<bossname>. Every player a
// kill counts for (core.bossKillers) is guaranteed their own since 2026-12-28; until
// then the player of the killing blow alone:
//   - dead_king      -> necronomicon_spell_book (T4)
//   - archevoker     -> evoker_spell_book (T3)
//   - fire_boss      -> blaze_spell_book (T3)
//   - valkyrie_queen -> magehunter (T3)
//
// THE WITHER -> simplyswords:dormant_relic (operator ruling 2026-10-11, decision
// sheet D1). Not an ISS book, but the same mechanism: guaranteed on a player's
// first Wither kill, and — unlike the four above, which have no repeat here —
// its `repeatChance` (15%, the pack's rate for a boss's unique sword) on every
// later kill. The relic had no source at all: Simply Swords only hands it out through
// its chest injection, which the pack strips. It is the base of the Righteous
// Relic and the Tainted Relic crafts.
//
// Tetra replacement files auto-convert dropped vanilla ISS books into our
// modular variants on inventory tick, so we drop vanilla items here.
//
// Memory: feedback_rhino_scoping.md (var X = function(){} inside try blocks)
// =============================================================================

try {
  var ItemEntity_fk = Java.loadClass('net.minecraft.world.entity.item.ItemEntity')
  var FIRST_KILL_DROPS = [
    { entity: 'irons_spellbooks:dead_king',       item: 'irons_spellbooks:necronomicon_spell_book', flag: 'dead_king' },
    { entity: 'irons_spellbooks:archevoker',      item: 'irons_spellbooks:evoker_spell_book',       flag: 'archevoker' },
    { entity: 'irons_spellbooks:fire_boss',       item: 'irons_spellbooks:blaze_spell_book',        flag: 'fire_boss' },
    { entity: 'aether:valkyrie_queen',            item: 'irons_spellbooks:magehunter',              flag: 'valkyrie_queen' },
    // repeatChance: after the first kill, this chance per kill (absent = first kill only)
    { entity: 'minecraft:wither',                 item: 'simplyswords:dormant_relic',               flag: 'wither_dormant_relic', repeatChance: 0.15 }
  ]

  // one reward item at the boss -> true when it is in the world
  var firstKillDrop = function (ent, entry) {
    var dropStack = Item.of(entry.item)
    if (!dropStack || dropStack.isEmpty()) {
      console.warn('[iss_first_kill] unknown item ' + entry.item + ' -- no drop, flag not set')
      return false
    }
    // [2026-10-13] An explicit item entity, as relic_boss_drops.js and
    // fragment_core_drops.js do. This was `ent.spawnAtLocation(dropStack)`: on
    // the real engine that call is AMBIGUOUS (the stack Item.of returns fits
    // both spawnAtLocation(ItemStack) and spawnAtLocation(ItemLike)) and threw
    // on every kill that got here, for all five bosses: no first-kill reward
    // was ever dropped. Measured on a full-pack boot, a Wither killed by a player.
    var dropLevel = ent.level
    var dropEntity = new ItemEntity_fk(dropLevel, ent.getX(), ent.getY(), ent.getZ(), dropStack)
    dropEntity.setDefaultPickUpDelay()
    dropLevel.addFreshEntity(dropEntity)
    // liveness: a first-kill reward was dropped (the Wither's Dormant Relic has a name of its own)
    if (entry.entity === 'minecraft:wither') icraft.live.fired('wither-relic')
    else icraft.live.fired('first-kill-book')
    return true
  }

  EntityEvents.death(icraft.guard('loot/iss_boss_first_kill', 'EntityEvents.death', function(event) {
    try {
      var ent = event.entity
      if (!ent) return
      // The boss this entity IS (boss registry, `sameAs`): the Wither a player fights
      // is progressivebosses:wither, never minecraft:wither. Until 2026-10-13 this
      // compared the raw type, so the Wither's entry below never matched a kill.
      var entityType = icraft.bosses.canon(global.icraft.core.entityId(ent))
      var entry = null
      for (var i = 0; i < FIRST_KILL_DROPS.length; i++) {
        if (entityType === FIRST_KILL_DROPS[i].entity) entry = FIRST_KILL_DROPS[i]
      }
      if (entry === null) return

      // [2026-10-11] The flag key is `icraft_fk2_...`, not the old
      // `icraft_first_kill_...`: until then this handler set the flag and then
      // threw (`Item.of(id).itemStack` is undefined and Level has no `dropItem`),
      // so every old flag was set WITHOUT a reward. A new key gives each player
      // the guarantee once; the old keys are ignored.
      var flagKey = 'icraft_fk2_' + entry.flag
      // Everyone the kill counts for (core.bossKillers) who has not had the
      // guarantee gets it, one item each. The repeat chance is the BOSS's: one roll
      // per kill, however many veterans stand there.
      var killers = global.icraft.core.bossKillers(ent, event.source)
      var veteran = null
      for (var k = 0; k < killers.length; k++) {
        var killer = killers[k]
        if (killer.persistentData.getBoolean(flagKey)) { veteran = killer; continue }
        // the flag is set only after the drop call returned
        if (!firstKillDrop(ent, entry)) return
        killer.persistentData.putBoolean(flagKey, true)
        killer.tell('§dThe §5' + entry.entity.split(':')[1].replace(/_/g, ' ') + '§d falls. A first-kill reward materializes.')
        console.log('[iss_first_kill] ' + killer.username + ' first-killed ' + entry.entity + ' -> ' + entry.item)
      }
      if (veteran !== null && entry.repeatChance > 0 && Math.random() < entry.repeatChance && firstKillDrop(ent, entry)) {
        console.log('[iss_first_kill] ' + veteran.username + ' repeat kill of ' + entry.entity + ' -> ' + entry.item)
      }
    } catch (e) {
      console.warn('[iss_first_kill] handler threw: ' + e)
    }
  }))

  console.log('[IridescentCraft] iss_boss_first_kill loaded -- ' + FIRST_KILL_DROPS.length + ' first-kill guarantees armed (4 ISS books, the Wither\'s Dormant Relic)')
} catch (e) {
  console.warn('[IridescentCraft] iss_boss_first_kill bootstrap FAILED: ' + e)
}
