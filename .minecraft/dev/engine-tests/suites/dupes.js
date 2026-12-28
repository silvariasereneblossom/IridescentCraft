// =============================================================================
// DUPES -- nothing the pack hands out for free can be run in a circle, and a death
// is paid for once (audit 2026-12-28: A1, A3, A16, F2, CB-09, A6, SC-04).
// The scripts run whole, through the handlers they register. The aptitudes and the
// origin of a test player are answered here; the scores are the mock scoreboard's.
// =============================================================================
var DU_APT = {}, DU_PHANTOM = {}
var DU_uid = function (p) { return String(p.uuid.toString()) }
global.icraft.aptitude.all = function (player) { return DU_APT[DU_uid(player)] || null }
global.icraft.origin.is = function (player, layer, id) { return id === 'origins:phantom' && DU_PHANTOM[DU_uid(player)] === true }
var DU_names = ['strength', 'constitution', 'dexterity', 'defense', 'intelligence', 'building', 'magic', 'luck']
var DU_n = 0
var DU_player = function (levels, scores) {
  var p = T_newPlayer('Tester' + (++DU_n), 'minecraft:overworld', 0.5, 64, 0.5)
  var a = { total: 0 }
  DU_names.forEach(function (n) { a[n] = (levels && levels[n]) || 0 })
  DU_APT[DU_uid(p)] = a
  for (var s in (scores || {})) T.score(T_server, String(p.username), s, scores[s])
  return p
}
var DU_popped = function () { var l = T.strings(T.get(T_OW, 'popped')); var out = []; for (var i = 0; i < l.size(); i++) out.push(String(l.get(i)).split(' ')[0]); T.get(T_OW, 'popped').clear(); return out.join(',') }
var DU_given = function (p) { var g = T.get(p, 'given'); var out = []; for (var i = 0; i < g.size(); i++) out.push(String(g.get(i).id)); g.clear(); return out.join(',') }
var DU_silk = function () { return new MStack('minecraft:netherite_pickaxe', 1).t_ench('minecraft:silk_touch', 1) }
var DU_pick = function () { return new MStack('minecraft:netherite_pickaxe', 1) }
var DU_x = 100
// a block somewhere new, put there by the world or by a player, broken with the tool; answers the bonus drops
var DU_mine = function (p, id, tool, placed, roll) {
  var x = DU_x++
  T.block(T_OW, x, 64, 0, id)
  var block = T_OW.getBlock(x, 64, 0)
  if (placed) { T_rand(0.999); T_fire('B.placed', { player: p, entity: p, block: block, level: T_OW, server: T_server }) }
  T.wear(p, 'mainhand', tool)
  T_rand(roll)
  T_fire('B.broken', { player: p, entity: p, block: block, level: T_OW, server: T_server })
  T_rand()
  return DU_popped()
}
var DU_dupes = global.icraft.dupes

;[['minecraft:iron_ore', 'minecraft:raw_iron'], ['minecraft:deepslate_diamond_ore', 'minecraft:diamond'], ['minecraft:glowstone', 'minecraft:glowstone_dust'],
  ['somemod:shiny_rock', 'somemod:gem']].forEach(function (d) { T.drop(T_OW, d[0], d[1]) })
T.blockTag(T_OW, 'somemod:shiny_rock', 'forge:ores')
;[['minecraft:oak_planks', 'minecraft:planks'], ['minecraft:cobblestone', 'forge:cobblestone'], ['minecraft:white_wool', 'minecraft:wool'], ['minecraft:beacon', 'minecraft:beacon_base_blocks']]
  .forEach(function (t) { T.blockTag(T_OW, t[0], t[1]) })

T_run('dupes: loads', function () {
  ok(T_LOAD_ERRORS.length === 0, 'every script loads: ' + T_LOAD_ERRORS.join(' / ').substring(0, 300))
  ok(icraft.lib.has('dupes') === true, 'the library announced itself')
})

T_run('what counts as an ore', function () {
  var at = function (id) { T.block(T_OW, 1, 64, 1, id); return DU_dupes.isOre(T_OW.getBlock(1, 64, 1)) }
  ok(at('minecraft:iron_ore') && at('minecraft:deepslate_diamond_ore') && at('mekanism:osmium_ore'), 'an id whose path ends in _ore')
  ok(at('somemod:shiny_rock'), 'a block in #forge:ores, whatever it is called')
  ok(!at('twilightforest:twilight_oak_log') && !at('industrialforegoing:machine_frame_simple') && !at('minecraft:spore_blossom'), 'not a block with "ore" somewhere in its id (f-ORE-st, f-ORE-going, sp-ORE)')
})

T_run('Fortune\'s Favor and Motherlode', function () {
  var p = DU_player({ luck: 30 })
  ok(DU_mine(p, 'minecraft:iron_ore', DU_pick(), false, 0.2) === 'minecraft:raw_iron', 'a grown ore pays one more roll of its drops')
  ok(DU_mine(p, 'minecraft:iron_ore', DU_pick(), false, 0.001) === 'minecraft:raw_iron,minecraft:raw_iron,minecraft:raw_iron,minecraft:raw_iron,minecraft:raw_iron', 'with Motherlode as well: four and one')
  ok(DU_mine(p, 'minecraft:deepslate_diamond_ore', DU_silk(), false, 0) === '', 'Silk Touch: the ore block is never paid, grown')
  ok(DU_mine(p, 'minecraft:deepslate_diamond_ore', DU_silk(), true, 0) === '', 'nor placed')
  ok(DU_mine(p, 'minecraft:ancient_debris', DU_pick(), false, 0) === '', 'ancient debris drops itself: never paid')
  ok(DU_mine(p, 'minecraft:diamond_block', DU_pick(), false, 0) === '', 'nor a storage block, by Motherlode')
  ok(DU_mine(p, 'minecraft:iron_ore', DU_pick(), true, 0) === '', 'a placed ore pays nothing')
  ok(DU_mine(p, 'minecraft:glowstone', DU_pick(), true, 0) === '' && DU_mine(p, 'minecraft:glowstone', DU_pick(), false, 0.001).split(',').length === 4, 'placed glowstone pays nothing, grown glowstone pays Motherlode')
  ok(DU_mine(p, 'twilightforest:twilight_oak_log', DU_pick(), false, 0.2) === '', 'a Twilight Forest log is no ore')
})

T_run('the mark of a placed block', function () {
  var p = DU_player()
  T.block(T_OW, 5, 64, 5, 'minecraft:iron_ore')
  var block = T_OW.getBlock(5, 64, 5)
  ok(!DU_dupes.isPlaced(block), 'no mark before')
  T_fire('B.placed', { player: p, entity: p, block: block, level: T_OW, server: T_server })
  ok(DU_dupes.isPlaced(block), 'marked when it is placed')
  T.block(T_OW, 5, 64, 5, 'minecraft:gold_ore')
  ok(!DU_dupes.isPlaced(block), 'another block that came to stand there is not the placed one')
  T.block(T_NETHER, 5, 64, 5, 'minecraft:iron_ore')
  ok(!DU_dupes.isPlaced(T_NETHER.getBlock(5, 64, 5)), 'nor the same place in another dimension')
})

T_run('Ore Processing', function () {
  var p = DU_player(null, { icraft_ore_processing: 100 })
  ok(DU_mine(p, 'minecraft:iron_ore', DU_pick(), false, 0.5) === 'minecraft:raw_iron', 'a grown ore pays its raw ore')
  ok(DU_mine(p, 'minecraft:iron_ore', DU_silk(), false, 0.5) === '', 'not when the break hands the block back')
  ok(DU_mine(p, 'minecraft:iron_ore', DU_pick(), true, 0.5) === '', 'not for a placed ore')
})

T_run('Thrifty Hands', function () {
  var p = DU_player({ building: 15 })
  var place = function (id) {
    T.block(T_OW, 7, 64, 7, id); T_rand(0.01)
    T_fire('B.placed', { player: p, entity: p, block: T_OW.getBlock(7, 64, 7), level: T_OW, server: T_server }); T_rand()
    return DU_given(p)
  }
  ok(place('minecraft:oak_planks') === 'minecraft:oak_planks' && place('minecraft:cobblestone') === 'minecraft:cobblestone' && place('minecraft:white_wool') === 'minecraft:white_wool', 'planks, cobblestone and wool come back')
  ok(place('minecraft:diamond_block') === '' && place('minecraft:beacon') === '' && place('minecraft:netherite_block') === '', 'a diamond block, a beacon, a netherite block never do')
})

// ---- recipes ------------------------------------------------------------------
var DU_C = 'minecraft:crafting_shaped', DU_nine = function (id) { var a = []; for (var i = 0; i < 9; i++) a.push([id]); return a }
T_recipe(DU_C, 'create:brass_block', DU_nine('create:brass_ingot'))
T_recipe(DU_C, 'create:brass_ingot', [['create:brass_block']])
T_recipe(DU_C, 'create:brass_ingot', DU_nine('create:brass_nugget'))
T_recipe(DU_C, 'create:brass_nugget', [['create:brass_ingot']])
T_recipe(DU_C, 'create:shaft', [['create:andesite_alloy'], [], ['create:andesite_alloy']])
T_recipe(DU_C, 'minecraft:iron_ingot', [['minecraft:iron_block']])
T_recipe(DU_C, 'minecraft:iron_block', DU_nine('minecraft:iron_ingot'))
T_recipe(DU_C, 'minecraft:iron_helmet', [['minecraft:iron_ingot'], ['minecraft:iron_ingot']])
T_recipe('minecraft:smelting', 'minecraft:iron_nugget', [['minecraft:iron_helmet']])
T_recipe('minecraft:stonecutting', 'minecraft:oak_planks', [['minecraft:oak_slab']])
T_recipe(DU_C, 'minecraft:oak_slab', [['minecraft:oak_planks'], ['minecraft:oak_planks'], ['minecraft:oak_planks']])
T_recipe(DU_C, 'moreartifacts:balloon', DU_nine('minecraft:white_wool'))
T_recipe('minecraft:smithing', 'moreartifacts:ankh_shield', [['minecraft:shield'], ['moreartifacts:balloon']])
var DU_craft = function (p, id) {
  for (var i = 0; i < 50; i++) T_OW.t_endTick(1)     // past the two-second cooldowns
  T.set(T_server, 'tick', T.num(T_server, 'tick') + 50)
  T_rand(0)
  T_fire('I.crafted', { player: p, entity: p, item: new MStack(id, 1), level: T_OW, server: T_server })
  T_rand()
  return DU_given(p)
}
var DU_crafter = DU_player({ building: 30 }), DU_bonus = DU_player(null, { icraft_craft_bonus: 100 })

T_run('what the recipes say', function () {
  ok(DU_dupes.reversible('create:brass_block') === true && DU_dupes.reversible('create:brass_ingot') === true && DU_dupes.reversible('create:brass_nugget') === true, 'block, ingot and nugget all craft back')
  ok(DU_dupes.reversible('minecraft:oak_slab') === true, 'a stonecutter counts as a way back')
  ok(DU_dupes.reversible('create:shaft') === false && DU_dupes.reversible('minecraft:iron_helmet') === false, 'a shaft and a helmet do not (a furnace is no way back)')
  ok(DU_dupes.craftable('moreartifacts:balloon') === true && DU_dupes.craftable('moreartifacts:ankh_shield') === true && DU_dupes.craftable('artifacts:night_vision_goggles') === false, 'craftable is any recipe type, smithing included')
  var raw = new MStack('create:brass_block', 1).id
  ok(typeof raw === 'object' && DU_dupes.reversible(raw) === true, 'an id read from a stack (a Java string) is found')
})

T_run('Craft Bonus and the craft refunds', function () {
  ok(DU_craft(DU_bonus, 'create:shaft') === 'create:shaft', 'Craft Bonus copies a shaft')
  ok(DU_craft(DU_bonus, 'create:brass_block') === '' && DU_craft(DU_bonus, 'create:brass_ingot') === '', 'but no brass block and no brass ingot')
  ok(DU_craft(DU_crafter, 'minecraft:iron_helmet') === 'minecraft:iron_ingot,minecraft:iron_ingot', 'Resourceful and Master Craftsman refund an iron helmet')
  ok(DU_craft(DU_crafter, 'minecraft:iron_ingot') === '' && DU_craft(DU_crafter, 'minecraft:iron_block') === '', 'but not iron crafted out of its block and back')
})

T_run('the relic sink', function () {
  ok(relicEssenceValue('moreartifacts:balloon') === 0 && relicEssenceValue('moreartifacts:ankh_shield') === 0, 'a craftable curio is worth nothing, by namespace or by its own row')
  ok(relicEssenceValue('artifacts:night_vision_goggles') > 0 && relicEssenceValue('iridescent_relics:frostmaw_heart') > 0, 'a found curio and a boss relic keep their value')
})

// ---- durability ---------------------------------------------------------------
var DU_tagged = function (s) { return !!(s.nbt && s.nbt.getBoolean('icraft_broken')) }
T_run('an unused item is not broken', function () {
  var p = DU_player()
  var sweep = function (stack) { T.slot(p, 5, stack); global.tick_durabilityFullSweep({ player: p, server: T_server }); return p.inventory.getItem(5) }
  ok(!DU_tagged(sweep(new MStack('aether:cold_parachute', 1).t_durability(1, 0))), 'durability 1, unused: not tagged')
  ok(!DU_tagged(sweep(new MStack('aether:cold_parachute', 1).t_durability(1, 0).t_nbt('icraft_broken', true))), 'a wrong tag on it is taken off')
  ok(DU_tagged(sweep(new MStack('minecraft:iron_pickaxe', 1).t_durability(250, 249))), 'an iron pickaxe with 1 durability left is broken')
  T.wear(p, 'mainhand', new MStack('aether:cold_parachute', 1).t_durability(1, 0))
  global.tick_deathPenaltyBrokenCheck({ player: p, server: T_server })
  ok(!DU_tagged(p.mainHandItem), 'nor is the one in hand tagged by the held-item check')
  var tagged = new MStack('aether:cold_parachute', 1).t_durability(1, 0).t_nbt('icraft_broken', true)
  T.slot(p, 6, tagged)
  T_fire('P.loggedIn', { player: p, server: T_server })
  ok(!DU_tagged(p.inventory.getItem(6)), 'the login sweep takes a wrong tag off too')
})

// ---- death --------------------------------------------------------------------
var DU_dressed = function () {
  var p = DU_player()
  T.wear(p, 'chest', new MStack('minecraft:iron_chestplate', 1).t_durability(240, 0))
  T.wear(p, 'mainhand', new MStack('aether:cold_parachute', 1).t_durability(1, 0))
  return p
}
var DU_die = function (p) { T.set(p, 'invulnerableTime', 0); p.attack(p.damageSources().fellOutOfWorld(), 1000); return p.alive === false }
// a respawn as the game does it: a new entity with the gear and the persistent data, the event before the entity tags
var DU_respawn = function (old, keepData) {
  var p = DU_player()
  ;['chest', 'mainhand'].forEach(function (s) { T.wear(p, s, old.getEquipment(s)) })
  ;['icraft_phantom_collapse_until', 'icraft_phantom_collapsed'].forEach(function (k) { if (old.persistentData.contains(k)) p.persistentData.put(k, old.persistentData.get(k)) })
  T_fire('P.respawned', { player: p, oldPlayer: old, keepData: keepData === true, level: T_OW, server: T_server })
  return p
}
T_run('the death penalty is taken at the respawn', function () {
  var p = DU_dressed()
  ok(DU_die(p) && Number(p.chestArmorItem.damageValue) === 0, 'the death itself takes nothing')
  var np = DU_respawn(p)
  ok(Number(np.chestArmorItem.damageValue) > 0 && String(A.told(np)).indexOf('Death penalty') >= 0, 'the respawn does, and says so (damage ' + np.chestArmorItem.damageValue + ')')
  ok(!DU_tagged(np.mainHandItem), 'the unused item of 1 durability in hand is not tagged broken')
  var back = DU_dressed()
  ok(Number(DU_respawn(back, true).chestArmorItem.damageValue) === 0, 'the return from the End is no death')
  var shulk = DU_dressed(); shulk.tags.add('icraft_shulk'); DU_die(shulk)
  ok(Number(DU_respawn(shulk).chestArmorItem.damageValue) * 2 === Number(np.chestArmorItem.damageValue), 'a Shulk pays half: the tag is read from the player who died')
})

T_run('the Phantom', function () {
  var p = DU_dressed()
  DU_PHANTOM[DU_uid(p)] = true
  T.hooks(T_OW, function () { return false }, function (victim, source) {
    var ev = T_fire('E.death', { entity: victim, source: source, level: T_OW, server: T_server, player: victim })
    if (ev.cancelled) T.set(victim, 'alive', true)
  })
  ok(!DU_die(p) && Number(p.health) === 1, 'the first death is cancelled')
  ok(Number(p.chestArmorItem.damageValue) === 0 && String(A.told(p)).indexOf('Death penalty') < 0, 'and costs nothing')
  T.clearEffects(p)
  global.tick_phantomUndeath({ server: T_server })
  ok(DU_die(p), 'milk does not re-arm it: the second death stands')
  var np = DU_respawn(p)
  DU_PHANTOM[DU_uid(np)] = true
  ok(!np.persistentData.contains('icraft_phantom_collapse_until') && !np.persistentData.getBoolean('icraft_phantom_collapsed'), 'a real death ends the lock')
  ok(!DU_die(np), 'and the respawned player has the power again')
  T.set(T_OW, 'gameTime', T.num(T_OW, 'gameTime') + 6001)
  A.clearTold(np)
  global.tick_phantomUndeath({ server: T_server })
  ok(String(A.told(np)).indexOf('feel whole again') >= 0 && !DU_die(np), 'after five minutes it is told so, and the power is back')
})

// last: from here on the recipes cannot be read
T_run('recipes that cannot be read pay nothing', function () {
  T_recipesBroken = true
  T_loadAll([DU_LIB])
  var lib = global.icraft.dupes
  ok(lib.reversible('create:shaft') === null && lib.craftable('artifacts:night_vision_goggles') === null, 'the answers are null, not false')
  ok(relicEssenceValue('artifacts:night_vision_goggles') === 0, 'the relic sink pays nothing')
  ok(DU_craft(DU_bonus, 'create:shaft') === '', 'Craft Bonus copies nothing')
  ok(T_LOG.error.filter(function (l) { return l.indexOf('the recipes could not be read') >= 0 }).length === 1, 'and the log says it once')
})
