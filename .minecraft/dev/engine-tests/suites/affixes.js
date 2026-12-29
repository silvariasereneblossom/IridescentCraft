// Suite affixes: kubejs/server_scripts/affixes/affix_effects.js and the affix definitions it needs.
// Part 1 holds the two together: every name the script tests has a definition, every definition a display
// name, and a definition switches on no branch but its own beyond the list below. Part 2 runs every branch
// an affix item reaches, one affix at a time, on an item that carries the real affix id (never the lore route).

// ---- part 1: names against definitions ---------------------------------------------------------------
var AFX_key = function (name) { return String(name).toLowerCase().replace(/'/g, '').replace(/[ -]/g, '_') }
// A name that is a substring of more than one id. The script has always matched this way; what a second id
// gets out of it is known and on this list. A new line here is a new affix with somebody else's effect.
var AFX_SHARED = {
  'Chorus': 'chorus_mending chorus_shift',            // Chorus Mending armour also teleports below 20% health
  'Hardened': 'battle_hardened hardened',             // Hardened armour also counts nearby mobs
  'Mending': 'chorus_mending mending_touch',          // Chorus Mending armour also regenerates when hit
  'Phantom': 'phantom_dash phantom_glow',             // a Phantom Glow weapon also dashes
  'Reflective': 'reflective reflective_shield',       // the shield reflects as the armour does
  'Resonance': 'arcane_resonance ender_resonance sculk_resonance',
  'Shulker': 'ranged/mob_effect/shulkers shulker_guard',   // (a bow in the hand counts as gear)
  'Siphon': 'ender_siphon siphoning',                 // Siphoning weapons also restore durability
  'Valkyrie': 'valkyrie_ascension valkyries_strike',  // (a weapon test; Ascension is armour)
  'Dominion': 'dragons_dominion ends_dominion'        // (a weapon test; Dragon's Dominion is armour)
}
T_run('every name the script tests has a definition', function () {
  ok(T_AFFIX.read === T_AFFIX.calls && T_AFFIX.names.length >= 100, 'every has() and anyHas() call was read (' + T_AFFIX.read + ' of ' + T_AFFIX.calls + ' calls, ' + T_AFFIX.names.length + ' names)')
  var missing = [], shared = {}
  for (var i = 0; i < T_AFFIX.names.length; i++) {
    var n = T_AFFIX.names[i], hit = []
    for (var id in T_AFFIX.defs) if (id.indexOf(AFX_key(n)) >= 0) hit.push(id)
    if (hit.length === 0) missing.push(n)
    if (hit.length > 1) shared[n] = hit.sort().join(' ')
  }
  ok(missing.length === 0, 'no name without a definition (' + missing.join(', ') + ')')
  var odd = []
  for (var s in shared) if (AFX_SHARED[s] !== shared[s]) odd.push(s + ': ' + shared[s])
  for (var t in AFX_SHARED) if (!shared[t]) odd.push(t + ' is no longer shared')
  ok(odd.length === 0, 'a name shared by two definitions is on the list (' + odd.join('; ') + ')')
})
T_run('every definition can be rolled and has its five names', function () {
  var lang = {}, noName = [], noRoll = []
  for (var i = 0; i < T_AFFIX.lang.length; i++) lang[T_AFFIX.lang[i]] = true
  var parts = ['', '.pre', '.prefix', '.suf', '.suffix']
  for (var id in T_AFFIX.defs) {
    var d = T_AFFIX.defs[id]
    // (an id with a folder replaces a definition of Apotheosis, which names it itself)
    for (var p = 0; p < parts.length; p++) if (id.indexOf('/') < 0 && !lang['affix.apotheosis:' + id + parts[p]]) noName.push(id + parts[p])
    if (d.type === 'apotheosis:attribute' && (d.types.length === 0 || d.rarities.length === 0)) noRoll.push(id)
  }
  ok(noName.length === 0, 'display names (' + noName.join(', ') + ')')
  ok(noRoll.length === 0, 'an attribute affix names its item types and rarities (' + noRoll.join(', ') + ')')
})

// ---- part 2: the effects ---------------------------------------------------------------------------
var AFX_x = 0
var AFX_seen = {}
var AFX_level = function (dim) { return T_level(dim || 'minecraft:overworld') }
var AFX_item = function (id, item) {
  AFX_seen[id] = true
  if (!T_AFFIX.defs[id]) throw new Error('no definition ' + id)
  return new MStack(item || 'minecraft:iron_sword', 1).t_durability(200, 100).t_affix('apotheosis:' + id, 'apotheosis:mythic')
}
// a player on ground nobody stood on before
var AFX_player = function (dim, y) {
  AFX_x += 1000
  return T_newPlayer('afx' + AFX_x, dim, AFX_x + 0.5, y === undefined ? 64 : y, 0.5)
}
var AFX_mob = function (p, dx, type, hp) { return T_mob(type || 'minecraft:zombie', String(p.level.dimension), p.x + dx, p.y, p.z, hp || 100) }
var AFX_melee = function (e) { return new MSource(e.player ? 'minecraft:player_attack' : 'minecraft:mob_attack', e, e) }
var OFF = 'icraft.affixes.offensive', DEF = 'icraft.affixes.defensive'
// one hit of 10; returns the amount left after the affix handler
var AFX_hit = function (p, target, amount) { T_only(OFF); var ev = T_fireHurt(target, AFX_melee(p), amount || 10); T_only(null); return Number(ev.amount) }
var AFX_struck = function (p, source, amount) { T_only(DEF); var ev = T_fireHurt(p, source, amount === undefined ? 10 : amount); T_only(null); return Number(ev.amount) }
var AFX_hits = function (e) { return T.join(T.get(e, 'hits')) }
var AFX_kill = function (p, victim) { return T_fire('E.death', { entity: victim, source: AFX_melee(p), level: p.level, server: T_server, player: null }) }
var AFX_die = function (p, source) { p.setHealth(0); return T_fire('E.death', { entity: p, source: source, level: p.level, server: T_server, player: p }) }
var AFX_tick = function () { global.tick_affixEffects({ server: T_server }) }
var AFX_wait = function (level, ticks) { T.set(level, 'gameTime', T.num(level, 'gameTime') + ticks) }
var AFX_armed = function (id, dim, y) { var p = AFX_player(dim, y); p.t_hold(AFX_item(id)); return p }
var AFX_worn = function (id, dim, y, slot) { var p = AFX_player(dim, y); p.t_wear(slot || MSlot.CHEST, AFX_item(id, 'minecraft:iron_chestplate')); return p }
var eff = function (e, id) { return Number(T.effectAmp(e, 'minecraft:' + id)) }   // amplifier, -1 = not there
var OW = AFX_level()

T_run('weapon: damage multipliers', function () {
  T_rand(0.999); T.set(OW, 'light', 7)
  var p = AFX_armed('twilit'); near(AFX_hit(p, AFX_mob(p, 2)), 11.5, 'Twilit at light 7')
  T.set(OW, 'light', 15); near(AFX_hit(p, AFX_mob(p, 2)), 10, 'Twilit at light 15')
  T.set(OW, 'light', 2); p = AFX_armed('abyssal_edge'); var z = AFX_mob(p, 2)
  near(AFX_hit(p, z), 12, 'Abyssal Edge in the dark'); ok(eff(z, 'darkness') === 0, 'Abyssal Edge: Darkness')
  T.set(OW, 'light', 15)
  p = AFX_armed('worldbreaker'); near(AFX_hit(p, AFX_mob(p, 2)), 11.5, 'Worldbreaker')
  p = AFX_armed('valkyries_strike'); near(AFX_hit(p, AFX_mob(p, 2)), 10, "Valkyrie's Strike on the ground")
  T.set(p, 'ground', false); near(AFX_hit(p, AFX_mob(p, 2)), 12.5, "Valkyrie's Strike in the air")
  p = AFX_armed('rotbane'); T.effect(p, 'minecraft:poison', 100, 0)
  near(AFX_hit(p, AFX_mob(p, 2, 'undergarden:rotling')), 12.5, 'Rotbane on an Undergarden mob')
  ok(eff(p, 'poison') === -1, 'Rotbane cures poison'); near(AFX_hit(p, AFX_mob(p, 2)), 10, 'Rotbane on a zombie')
  p = AFX_armed('ends_dominion'); near(AFX_hit(p, AFX_mob(p, 2, 'minecraft:enderman')), 12.5, "End's Dominion on an enderman")
  near(AFX_hit(p, AFX_mob(p, 2)), 10, "End's Dominion on a zombie")
  near(AFX_struck(p, AFX_melee(AFX_mob(p, 2))), 10, "End's Dominion takes nothing off a hit (that is Dragon's Dominion)")
  p = AFX_armed('gaias_judgment'); z = AFX_mob(p, 2); T.set(z, 'health', 20); near(AFX_hit(p, z), 14, "Gaia's Judgment at 20% health")
  p = AFX_armed('primordial_force'); z = AFX_mob(p, 2); T.set(z, 'armor', 20); near(AFX_hit(p, z), 13, 'Primordial Force against 20 armour')
  p = AFX_armed('celestial_radiance'); var friend = T_newPlayer('afxfriend', undefined, p.x + 2, p.y, p.z); friend.setHealth(10)
  near(AFX_hit(p, AFX_mob(p, 2)), 12.5, 'Celestial Radiance on undead (was 2x)'); near(friend.health, 10.5, 'Celestial Radiance heals a player near by')
  near(AFX_hit(p, AFX_mob(p, 2, 'minecraft:spider')), 10, 'Celestial Radiance on a spider')
})
T_run('weapon: stacks and their end', function () {
  T_rand(0.999)
  var i
  var p = AFX_armed('entropic'), z = AFX_mob(p, 2)
  near(AFX_hit(p, z), 10, 'Entropic, first hit'); near(AFX_hit(p, z), 10.5, 'second'); near(AFX_hit(p, z), 11, 'third')
  AFX_wait(OW, 61); near(AFX_hit(p, z), 10, 'Entropic after 3 s'); for (i = 0; i < 14; i++) AFX_hit(p, z)
  near(AFX_hit(p, z), 15, 'Entropic at its limit')
  p = AFX_armed('bleeding'); z = AFX_mob(p, 2); AFX_hit(p, z); ok(eff(z, 'poison') === 0, 'Bleeding, one stack')
  for (i = 0; i < 7; i++) AFX_hit(p, z)
  ok(eff(z, 'poison') === 4, 'Bleeding, five stacks at most'); AFX_wait(OW, 101); AFX_hit(p, z); ok(eff(z, 'poison') === 0, 'Bleeding starts again after 5 s')
  p = AFX_armed('corroding'); z = AFX_mob(p, 2); AFX_hit(p, z); AFX_hit(p, z); ok(eff(z, 'weakness') === 1, 'Corroding, two stacks')
  AFX_wait(OW, 101); AFX_hit(p, z); ok(eff(z, 'weakness') === 0, 'Corroding starts again after 5 s')
  p = AFX_armed('relentless'); z = AFX_mob(p, 2); near(AFX_hit(p, z), 10, 'Relentless, first hit'); near(AFX_hit(p, z), 11, 'second')
  AFX_wait(OW, 61); near(AFX_hit(p, z), 10, 'Relentless after 3 s')
  p = AFX_armed('serpents_coil'); z = AFX_mob(p, 2); AFX_hit(p, z); ok(eff(z, 'poison') === 0, "Serpent's Coil: Poison I"); AFX_hit(p, z); AFX_hit(p, z); ok(eff(z, 'poison') === 1, 'third hit: Poison II')
  p = AFX_armed('permafrost'); z = AFX_mob(p, 2); for (i = 0; i < 4; i++) AFX_hit(p, z)
  ok(eff(z, 'slowness') === 0, 'Permafrost slows'); AFX_hit(p, z); ok(eff(z, 'slowness') === 127, 'the fifth hit holds')
  p = AFX_armed('natures_wrath'); z = AFX_mob(p, 2); var by = AFX_mob(p, 3); for (i = 0; i < 4; i++) AFX_hit(p, z)
  ok(AFX_hits(by) === '', "Nature's Wrath waits for the fifth hit"); AFX_hit(p, z); ok(AFX_hits(by) === 'minecraft:player_attack 4.000' && eff(by, 'poison') === 1 && eff(z, 'poison') === 1, "Nature's Wrath, fifth hit: " + AFX_hits(by))
})
T_run('weapon: procs on the target', function () {
  T_rand(0)
  var p = AFX_armed('silencing'), z = AFX_mob(p, 2); AFX_hit(p, z); ok(eff(z, 'slowness') === 3 && eff(z, 'weakness') === 2, 'Silencing')
  p = AFX_armed('reality_fracture'); z = AFX_mob(p, 2); AFX_hit(p, z); ok(eff(z, 'slowness') === 127 && eff(z, 'weakness') === 127, 'Reality Fracture')
  var z2 = AFX_mob(p, 2); AFX_hit(p, z2); ok(eff(z2, 'slowness') === -1, 'Reality Fracture is on cooldown')
  p = AFX_armed('necrotic_supremacy'); p.setHealth(10); z = AFX_mob(p, 2); AFX_hit(p, z); ok(eff(z, 'wither') === 1, 'Necrotic Supremacy: Wither II'); near(p.health, 11, 'and 10% back')
  p = AFX_armed('deepwound'); z = AFX_mob(p, 2); AFX_hit(p, z); ok(eff(z, 'wither') === 0, 'Deepwound: Wither I')
  p = AFX_armed('soulfire'); z = AFX_mob(p, 2); T.effect(z, 'minecraft:fire_resistance', 100, 0); AFX_hit(p, z); ok(eff(z, 'fire_resistance') === -1 && Number(z.remainingFireTicks) === 60, 'Soulfire')
  p = AFX_armed('harbingers_mark'); z = AFX_mob(p, 2); near(AFX_hit(p, z), 10, "Harbinger's Mark, the hit that marks")
  var other = T_newPlayer('afxother', undefined, p.x + 1, p.y, p.z); near(AFX_hit(other, z), 12.5, "another player's bare hand on the marked target")
  AFX_wait(OW, 100); near(AFX_hit(other, z), 10, 'the mark is gone after 5 s')
  p = AFX_armed('forgotten_kings_authority'); z = AFX_mob(p, 2); T.set(z, 'health', 14); near(AFX_hit(p, z), 24, "Forgotten King's Authority below 15%")
  T.set(z, 'health', 50); near(AFX_hit(p, z), 10, 'not at 50%'); z = AFX_mob(p, 2, 'minecraft:wither'); T.set(z, 'health', 5); near(AFX_hit(p, z), 10, 'not on a boss')
  p = AFX_armed('voidwalker'); z = AFX_mob(p, 8); var x0 = p.x; AFX_hit(p, z); near(p.x - x0, 3, 'Voidwalker, three blocks closer'); AFX_hit(p, z); near(p.x - x0, 3, 'then the cooldown')
  p = AFX_armed('voidwalker'); z = AFX_mob(p, 2); AFX_hit(p, z); ok(!p.persistentData.contains('icraft_voidwalk_cd'), 'Voidwalker: no jump, no cooldown')
})
T_run('weapon: area effects', function () {
  T_rand(0)
  var p = AFX_armed('electrified'), z = AFX_mob(p, 2), by = AFX_mob(p, 3); near(AFX_hit(p, z), 10, 'Electrified: the target itself'); ok(AFX_hits(by).indexOf('2.000') > 0 && AFX_hits(z) === '', 'the chain: ' + AFX_hits(by))
  p = AFX_armed('hydras_fury'); z = AFX_mob(p, 2); by = AFX_mob(p, 3); AFX_hit(p, z); ok(AFX_hits(by) === 'minecraft:player_attack 3.000', "Hydra's Fury splash: " + AFX_hits(by))
  p = AFX_armed('shockwave'); z = AFX_mob(p, 2); by = AFX_mob(p, 4); AFX_hit(p, z); AFX_hit(p, z); ok(AFX_hits(by) === 'minecraft:player_attack 4.000', 'Shockwave once in 2 s: ' + AFX_hits(by))
  p = AFX_armed('stormforged'); z = AFX_mob(p, 2); by = AFX_mob(p, 4); near(AFX_hit(p, z), 15, 'Stormforged: 5 on the target')
  ok(AFX_hits(by).indexOf('5.000') > 0 && AFX_hits(p) === '', 'Stormforged: near by ' + AFX_hits(by) + ', the attacker nothing')
  var bolts = T.strings(T.get(OW, 'lightning')); ok(bolts.length === 1 && String(bolts[0]).indexOf(' fx') > 0, 'Stormforged: the bolt is for the eye')
  p = AFX_armed('netherquake'); z = AFX_mob(p, 2); by = AFX_mob(p, 4); AFX_hit(p, z); ok(AFX_hits(by) === '', 'Netherquake needs a sprint')
  T.set(p, 'sprinting', true); AFX_hit(p, z); ok(AFX_hits(by) === 'minecraft:player_attack 5.000' && eff(by, 'slowness') === 2, 'Netherquake: ' + AFX_hits(by))
  p = AFX_armed('wardens_echo'); T.set(p, 'sprinting', true); z = AFX_mob(p, 2); by = AFX_mob(p, 5); near(AFX_hit(p, z), 18, "Warden's Echo"); ok(AFX_hits(by) === 'minecraft:sonic_boom 8.000', 'the boom: ' + AFX_hits(by)); near(AFX_hit(p, z), 10, 'then the cooldown')
  p = AFX_armed('starfall'); T.set(p, 'sprinting', true); z = AFX_mob(p, 2); by = AFX_mob(p, 4); near(AFX_hit(p, z), 16, 'Starfall'); ok(AFX_hits(by).indexOf('6.000') > 0 && Number(by.remainingFireTicks) === 40, 'the area: ' + AFX_hits(by))
})
T_run('weapon: kills', function () {
  T_rand(0)
  var p = AFX_armed('soulstealer'); AFX_kill(p, AFX_mob(p, 2)); ok(eff(p, 'absorption') === 1, 'Soulstealer')
  p = AFX_armed('invigorating'); AFX_kill(p, AFX_mob(p, 2)); ok(eff(p, 'speed') === 0, 'Invigorating')
  p = AFX_armed('spectral_wail'); var by = AFX_mob(p, 5); AFX_kill(p, AFX_mob(p, 2)); ok(eff(by, 'slowness') === 2 && eff(by, 'weakness') === 1, 'Spectral Wail')
  p = AFX_armed('harvesting'); AFX_kill(p, AFX_mob(p, 2)); ok(T.num(p, 'xpGiven') === 1, 'Harvesting, least'); T_rand(0.999); AFX_kill(p, AFX_mob(p, 2)); ok(T.num(p, 'xpGiven') === 3, 'Harvesting, most (was 14)'); T_rand(0)
  p = AFX_armed('ender_siphon'); AFX_kill(p, AFX_mob(p, 2)); ok(Number(p.mainHandItem.damageValue) === 90, 'Ender Siphon: 5% of 200')
  p = AFX_armed('magnetic'); var fresh = new MItemEntity(p.level, p.x + 4, p.y, p.z, new MStack('minecraft:bone', 1)), old = new MItemEntity(p.level, p.x + 4, p.y, p.z, new MStack('minecraft:bone', 1)); T.set(old, 'age', 200)
  AFX_kill(p, AFX_mob(p, 4)); var due = T_server.t_due(); ok(due.length === 1, 'Magnetic asks for one look, later'); due[0]()
  near(fresh.x, p.x, 'Magnetic brings the drop'); near(old.x, p.x + 4, 'and leaves what lay there'); ok(eff(p, 'speed') === -1, 'and gives no speed')
  p = AFX_armed('summoners_accord'); AFX_kill(p, AFX_mob(p, 2)); ok(AFX_SUMMONS.join() === 'owner irons_spellbooks:summoned_vex afx' + AFX_x + ' in world false,duration 600', "Summoner's Accord: " + AFX_SUMMONS.join())
  var i, n = 0, all = T.get(p.level, 'entities')
  for (i = 0; i < all.size(); i++) if (String(all.get(i).type) === 'irons_spellbooks:summoned_vex') n++
  ok(n === 1, 'one vex in the world'); T_rand(0.06); AFX_kill(p, AFX_mob(p, 2)); ok(AFX_SUMMONS.length === 2, 'not above 5%'); T_rand(0.999)
  p = AFX_armed('apex_predator'); near(AFX_hit(p, AFX_mob(p, 2)), 10, 'Apex Predator without a kill'); AFX_kill(p, AFX_mob(p, 2)); near(AFX_hit(p, AFX_mob(p, 2)), 10, 'a zombie does not count')
  for (i = 0; i < 7; i++) AFX_kill(p, AFX_mob(p, 2, 'minecraft:wither'))
  near(AFX_hit(p, AFX_mob(p, 2)), 12.5, 'Apex Predator after bosses, +25% at most'); AFX_wait(OW, 12001); near(AFX_hit(p, AFX_mob(p, 2)), 10, 'gone after 10 minutes')
})
T_run('armour: what a hit does', function () {
  T_rand(0.999)
  var p = AFX_worn('second_wind'); var z = AFX_mob(p, 2); AFX_struck(p, AFX_melee(z)); ok(eff(p, 'regeneration') === -1, 'Second Wind waits for 30% health'); p.setHealth(5); AFX_struck(p, AFX_melee(z)); ok(eff(p, 'regeneration') === 1, 'Second Wind')
  p = AFX_worn('mending_touch'); AFX_struck(p, AFX_melee(AFX_mob(p, 2))); ok(eff(p, 'regeneration') === 0, 'Mending Touch')
  p = AFX_worn('adaptable'); z = AFX_mob(p, 2); near(AFX_struck(p, AFX_melee(z)), 10, 'Adaptable, first of its type'); near(AFX_struck(p, AFX_melee(z)), 9, 'a repeat')
  p = AFX_worn('reflective'); z = AFX_mob(p, 2); AFX_struck(p, AFX_melee(z)); ok(AFX_hits(z) === '', 'Reflective, no luck'); T_rand(0); AFX_struck(p, AFX_melee(z)); ok(AFX_hits(z) === 'minecraft:thorns 3.500', 'Reflective: ' + AFX_hits(z)); T_rand(0.999)
  p = AFX_worn('ignis_core'); p.setHealth(10); near(AFX_struck(p, new MSource('minecraft:lava', null, null), 4), 0, 'Ignis Core takes no fire damage'); near(p.health, 11, 'heals 1'); AFX_struck(p, new MSource('minecraft:lava', null, null), 4); near(p.health, 11, 'not twice in a second (was 2 per hit)')
  AFX_wait(OW, 20); AFX_struck(p, new MSource('minecraft:lava', null, null), 4); near(p.health, 12, 'again after a second')
  p = AFX_worn('updraft'); near(AFX_struck(p, new MSource('minecraft:fall', null, null)), 5, 'Updraft halves a fall'); ok(eff(p, 'slow_falling') === 0, 'and carries'); near(AFX_struck(p, AFX_melee(AFX_mob(p, 2))), 10, 'Updraft: not a blow')
  p = AFX_worn('sculkheart'); z = AFX_mob(p, 3); AFX_struck(p, AFX_melee(z)); AFX_struck(p, AFX_melee(z)); ok(AFX_hits(z) === 'minecraft:sonic_boom 6.000', 'Sculkheart once in 10 s: ' + AFX_hits(z))
  p = AFX_worn('challengers_spirit'); z = AFX_mob(p, 2, 'minecraft:wither'); near(AFX_struck(p, AFX_melee(z)), 9, "Challenger's Spirit, from a boss"); near(AFX_hit(p, z), 11, 'on a boss'); near(AFX_hit(p, AFX_mob(p, 2)), 10, 'on a zombie')
  p = AFX_worn('dragons_dominion'); near(AFX_struck(p, AFX_melee(AFX_mob(p, 2))), 8.5, "Dragon's Dominion"); near(AFX_struck(p, new MSource('minecraft:fall', null, null)), 10, 'not on a fall')
  near(AFX_hit(p, AFX_mob(p, 2, 'minecraft:enderman')), 10, "Dragon's Dominion adds nothing against End mobs (that is End's Dominion)")
  p = AFX_worn('chorus_shift'); z = AFX_mob(p, 2); var x0 = p.x; AFX_struck(p, AFX_melee(z)); near(p.x, x0, 'Chorus Shift stays above 20% health'); p.setHealth(3); AFX_struck(p, AFX_melee(z)); ok(p.x !== x0, 'Chorus Shift'); var x1 = p.x; AFX_struck(p, AFX_melee(z)); near(p.x, x1, 'then the cooldown')
  p = AFX_worn('phantom_dash'); z = AFX_mob(p, 2); near(AFX_struck(p, AFX_melee(z)), 10, 'Phantom Dash needs a sprint'); T.set(p, 'sprinting', true); near(AFX_struck(p, AFX_melee(z)), 0, 'Phantom Dash'); near(AFX_struck(p, AFX_melee(z)), 10, 'then the cooldown')
  p = AFX_worn('valkyrie_ascension'); z = AFX_mob(p, 2); near(AFX_struck(p, AFX_melee(z)), 10, 'Valkyrie Ascension on the ground'); T.set(p, 'ground', false); near(AFX_struck(p, AFX_melee(z)), 8.5, 'in the air, taken'); near(AFX_hit(p, z), 11.5, 'in the air, dealt')
  p = AFX_worn('battle_hardened'); z = AFX_mob(p, 2); near(AFX_struck(p, AFX_melee(z)), 9.7, 'Battle Hardened, one mob'); for (var i = 0; i < 6; i++) AFX_mob(p, 3); near(AFX_struck(p, AFX_melee(z)), 8.5, 'five at most')
  p = AFX_worn('blazeforged'); z = AFX_mob(p, 2); p.setHealth(5); AFX_struck(p, AFX_melee(z)); ok(AFX_hits(z) === 'minecraft:on_fire 3.000' && Number(z.remainingFireTicks) === 60, 'Blazeforged: ' + AFX_hits(z))
  p = AFX_worn('berserkers'); near(AFX_hit(p, AFX_mob(p, 2)), 10, "Berserker's at full health"); p.setHealth(10); near(AFX_hit(p, AFX_mob(p, 2)), 11, 'at half'); p.setHealth(0.001); near(AFX_hit(p, AFX_mob(p, 2)), 12, 'at the end (never Strength IV)')
})
T_run('armour: the killing blow', function () {
  var blow = new MSource('minecraft:generic', null, null)
  var p = AFX_worn('undying_flame'), z = AFX_mob(p, 3); near(AFX_struck(p, blow, 500), 500, 'Undying Flame leaves the hit itself alone (armour comes after)'); near(p.health, 20, 'and the health')
  var ev = AFX_die(p, blow); ok(ev.cancelled === true, 'Undying Flame calls the death off'); near(p.health, 1, 'at 1 HP'); ok(AFX_hits(z) === 'minecraft:player_attack 8.000' && Number(z.remainingFireTicks) === 100, 'the nova: ' + AFX_hits(z))
  ev = AFX_die(p, blow); ok(ev.cancelled === false && Number(p.health) === 0, 'not twice in 5 minutes'); AFX_wait(OW, 6001); ev = AFX_die(p, blow); ok(ev.cancelled === true, 'again after 5 minutes')
  p = AFX_worn('immortal'); ev = AFX_die(p, blow); ok(ev.cancelled === true && Number(p.health) === 1 && eff(p, 'resistance') === 3, 'Immortal'); ev = AFX_die(p, blow); ok(ev.cancelled === false, 'not twice in 10 minutes')
  p = AFX_worn('immortal'); ev = AFX_die(p, new MSource('minecraft:out_of_world', null, null)); ok(ev.cancelled === false && !p.persistentData.contains('icraft_immortal_cd'), 'not in the void, and the cooldown is not spent')
  ev = AFX_die(p, new MSource('minecraft:generic_kill', null, null)); ok(ev.cancelled === false, 'not /kill')
  p = AFX_player(); p.t_wear(MSlot.CHEST, new MStack('minecraft:iron_chestplate', 1)); ev = AFX_die(p, blow); ok(ev.cancelled === false, 'no affix, no miracle')
  p = AFX_player(); p.t_wear(MSlot.CHEST, AFX_item('undying_flame')); p.t_wear(MSlot.LEGS, AFX_item('immortal')); AFX_die(p, blow); ok(!p.persistentData.contains('icraft_immortal_cd'), 'both worn: one at a time'); ev = AFX_die(p, blow); ok(ev.cancelled === true, 'then the other')
})
T_run('shields: only behind the raised shield', function () {
  T_rand(0)
  var shield = function (id) { var p = AFX_player(); p.t_wear(MSlot.OFFHAND, AFX_item(id, 'minecraft:shield')); p.setHealth(10); return p }
  var both = function (id, probe) {
    var p = shield(id), z = AFX_mob(p, 1); AFX_struck(p, AFX_melee(z)); ok(!probe(p, z), id + ': nothing with the shield down')
    T.set(p, 'blocking', true); AFX_struck(p, AFX_melee(z), 0); ok(probe(p, z), id + ': on a blocked hit')
  }
  both('gloomward', function (p, z) { return eff(z, 'blindness') === 0 })
  both('repulsing', function (p, z) { return eff(z, 'slowness') === 3 })
  both('absorbing', function (p, z) { return Number(p.health) === 10.5 })
  both('fortifying', function (p, z) { return eff(p, 'resistance') === 0 })
})
T_run('worn: the pass every 5 s', function () {
  T_rand(0.999)
  var TF = 'twilightforest:twilight_forest', END = 'minecraft:the_end', AE = 'aether:the_aether'
  var deep = AFX_worn('deeproot', undefined, -10), emb = AFX_worn('twilights_embrace', TF), embOut = AFX_worn('twilights_embrace'), iron = AFX_worn('ironwoods_resilience', TF)
  var dawn = AFX_worn('everdawn', 'blue_skies:everdawn', 140), strato = AFX_worn('stratospheric', AE), touched = AFX_worn('aether_touched', AE), spore = AFX_worn('sporeguard', 'undergarden:undergarden')
  var sculk = AFX_worn('sculk_resonance'), sculkMob = AFX_mob(sculk, 7), echo = AFX_worn('echolocating', undefined, 64, MSlot.HEAD), echoMob = AFX_mob(echo, 15), gaze = AFX_worn('void_gaze', undefined, 64, MSlot.HEAD), gazeMob = AFX_mob(gaze, 30)
  var magma = AFX_worn('magma_walker', 'minecraft:the_nether', 64, MSlot.FEET), night = AFX_worn('nightvision'), conv = AFX_worn('convergence'), att = AFX_worn('dimensional_attunement'), rep = AFX_worn('repairing')
  var shift = AFX_worn('chorus_shift', END), perf = AFX_worn('perfected_form'), perf4 = AFX_worn('perfected_form')
  perf4.t_wear(MSlot.LEGS, AFX_item('immortal')); perf4.t_wear(MSlot.HEAD, AFX_item('immortal')); perf4.t_wear(MSlot.FEET, AFX_item('immortal'))
  dawn.setHealth(10); shift.setHealth(10); T.effect(strato, 'minecraft:levitation', 100, 0); T.effect(spore, 'minecraft:nausea', 100, 0)
  AFX_tick()
  near(deep.maxHealth, 23, 'Deeproot below Y 0'); ok(eff(emb, 'regeneration') === 0 && eff(emb, 'speed') === 0 && eff(embOut, 'speed') === -1, "Twilight's Embrace, there and nowhere else")
  ok(eff(iron, 'resistance') === 0, "Ironwood's Resilience"); near(dawn.health, 10.5, 'Everdawn'); ok(eff(strato, 'levitation') === -1 && eff(strato, 'speed') === 0, 'Stratospheric')
  ok(eff(touched, 'speed') === 0, 'Aether-touched'); ok(eff(spore, 'nausea') === -1, 'Sporeguard')
  ok(eff(sculkMob, 'glowing') === 0 && eff(echoMob, 'glowing') === 0 && eff(gazeMob, 'glowing') === 0, 'Sculk Resonance, Echolocating and Void Gaze')
  ok(eff(magma, 'fire_resistance') === 0 && eff(night, 'night_vision') === 0, 'Magma Walker and Nightvision'); ok(eff(conv, 'strength') === 0 && eff(conv, 'resistance') === 0 && eff(att, 'strength') === 0, 'Convergence and Dimensional Attunement')
  near(shift.health, 10, 'Chorus Shift does not heal in the End (that is Chorus Mending)')
  ok(eff(perf, 'strength') === 0 && eff(perf4, 'strength') === 1, 'Perfected Form: I, and II with four mythic items (was III)')
  var worn = function () { return Number(rep.chestArmorItem.damageValue) }
  ok(worn() === 99, 'Repairing: one point'); AFX_tick(); ok(worn() === 99, 'not again 5 s later'); AFX_wait(OW, 1200); AFX_tick(); ok(worn() === 98, 'again after a minute')
  T.set(deep, 'y', 64); AFX_tick(); near(deep.maxHealth, 20, 'Deeproot comes off above ground')
  // the Chorus Mending heal is where it was
  var mend = AFX_worn('chorus_mending', END); mend.setHealth(10); AFX_tick(); near(mend.health, 10.5, 'Chorus Mending heals in the End')
})
T_run('nothing said, nothing left out', function () {
  ok(T_LOG.warn.length === 0 && T_LOG.error.length === 0, 'no warning and no error on the console')
  // every definition that came with ruling A4 (its comment names the script) was run above
  var out = []
  for (var id in T_AFFIX.defs) if (T_AFFIX.defs[id].thin && !AFX_seen[id]) out.push(id)
  ok(out.length === 0, 'every carrier of a scripted effect was run (' + out.join(', ') + ')')
})
