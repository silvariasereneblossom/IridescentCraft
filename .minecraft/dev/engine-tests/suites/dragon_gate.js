// =============================================================================
// DRAGON GATE -- end/dragon_exploration_gate.js: which dragon spawn is let through, and
// what a Dragon Summoning Crystal does in each state of the fight (2026-12-28, audit
// finding SP-04).
//
// The fight is a stand-in for net.minecraft...EndDragonFight as YUNG's Better End
// Island 2.0.6 patches it. Its rules were read from that jar and checked on a real
// server (internal repo, dev/audit-2026-12-28): tryRespawn() acts only when the dragon
// is dead, no scene runs, and EXACTLY four End Crystals stand 7 blocks out, one above
// the portal's floor.
// =============================================================================
var DG_END = T_level('minecraft:the_end')
var dg_crystals = function () {
  var out = [], es = T.get(DG_END, 'entities')
  for (var i = 0; i < Number(T.size(es)); i++) { var e = es.get(i); if (String(e.getType()) === 'minecraft:end_crystal') out.push(e) }
  return out
}
var dg_where = function () { return dg_crystals().map(function (e) { return e.x + ',' + e.y + ',' + e.z }).sort().join(' ') }
var dg_clear = function () { dg_crystals().forEach(function (e) { e.discard() }); var d = DG_END.getDragons(); for (var i = 0; i < d.size(); i++) d.get(i).discard() }
var DG_BP = __host.loadClass('mk.W$BlockPos')
var dg_fight = function (dead, killedBefore) {
  var f = { stage: null, tries: 0 }
  f.hasPreviouslyKilledDragon = function () { return killedBefore }
  f['betterendisland$getDragonRespawnStage'] = function () { return f.stage }
  f.saveData = function () { return { dragonKilled: function () { return dead }, exitPortalLocation: function () { return { isPresent: function () { return true }, get: function () { return new DG_BP(0, 60, 0) } } } } }
  f.tryRespawn = function () {
    f.tries++
    var n = dg_crystals().filter(function (e) {
      return e.y === 61 && ((Math.abs(e.x - 0.5) === 7 && e.z === 0.5) || (Math.abs(e.z - 0.5) === 7 && e.x === 0.5))
    }).length
    if (dead && f.stage === null && n === 4) f.stage = 'START'
  }
  T.set(DG_END, 'dragonFight', f)
  return f
}
var dg_n = 0
// a player at the fountain, sneaking, crystal in hand
var dg_player = function (explored) {
  var p = T_newPlayer('Seeker' + (++dg_n), 'minecraft:the_end', 2, 64, 2)
  if (explored) p.persistentData.putBoolean('icraft_end_explored', true)
  p.t_hold(new MStack('kubejs:dragon_summoning_crystal', 1))
  T.set(p, 'crouching', true)
  return p
}
var dg_away = function (p) { T.set(p, 'lvl', T_OW) }
var dg_use = function (p) { A.clearTold(p); global.tick_dragonSummonCrystal({ server: T_server }) }
var dg_kept = function (p) { return !p.mainHandItem.isEmpty() }
var dg_told = function (p, part) { return String(A.told(p)).indexOf(part) >= 0 }
var dg_summoned = function (p) { return p.persistentData.getBoolean('icraft_dragon_summoned') === true }
var dg_spawn = function () { return T_fire('E.spawned', { entity: new DG_Dragon(DG_END, 0, 80, 0), level: DG_END, server: T_server }) }
var DG_Dragon = __host.loadClass('mk.W$Dragon')

T_run('dragon gate: loads', function () {
  ok(T_LOAD_ERRORS.length === 0 && typeof global.tick_dragonSummonCrystal === 'function', 'the script loads: ' + T_LOAD_ERRORS.join(' / '))
})

T_run('dragon crystal: not explored yet', function () {
  dg_clear(); dg_fight(false, false)
  var p = dg_player(false)
  dg_use(p)
  ok(dg_kept(p) && !dg_summoned(p) && dg_told(p, 'Finish your End exploration first'), 'the crystal is kept and the player is told why')
  dg_use(p)
  ok(String(A.told(p)).indexOf('exploration') < 0, 'and is not told again two seconds later')
  dg_away(p)
})

T_run('dragon crystal: the first dragon', function () {
  dg_clear(); var f = dg_fight(false, false)
  var p = dg_player(true)
  ok(dg_spawn().cancelled === true, 'nobody has summoned it: its spawn is cancelled')
  dg_clear()
  dg_use(p)
  ok(!dg_kept(p) && dg_summoned(p) && f.tries === 0 && dg_crystals().length === 0, 'the crystal is used up, the gate opens, no idle End Crystals are placed')
  ok(dg_spawn().cancelled === false, 'the game\'s next try is let through')
  dg_clear()
  p.t_hold(new MStack('kubejs:dragon_summoning_crystal', 1))
  dg_use(p)
  ok(dg_kept(p) && dg_told(p, 'already on its way'), 'a second crystal before it comes is kept')
  dg_away(p)
})

T_run('dragon crystal: the opening scene is playing', function () {
  dg_clear(); var f = dg_fight(false, false); f.stage = 'START'
  var p = dg_player(true)
  dg_use(p)
  ok(!dg_kept(p) && dg_summoned(p), 'used during the scene: it opens the gate, or the scene would end with no dragon')
  dg_away(p)
})

T_run('dragon crystal: the dragon is dead', function () {
  dg_clear(); var f = dg_fight(true, true)
  var p = dg_player(true)
  dg_use(p)
  ok(f.stage === 'START' && !dg_kept(p), 'a respawn starts and the crystal is used up (tries ' + f.tries + ')')
  ok(dg_where() === '-6.5,61,0.5 0.5,61,-6.5 0.5,61,7.5 7.5,61,0.5', 'four End Crystals, 7 blocks out, one above the portal floor (' + dg_where() + ')')
  p.t_hold(new MStack('kubejs:dragon_summoning_crystal', 1))
  dg_use(p)
  ok(dg_kept(p) && f.tries === 1 && dg_crystals().length === 4 && dg_told(p, 'already on its way'), 'a second one while it runs is kept, nothing is placed')
  dg_away(p)
})

T_run('dragon crystal: refused without a trace', function () {
  dg_clear(); var f = dg_fight(true, true)
  var put = function () { var c = DG_END.createEntity('minecraft:end_crystal'); c.setPosition(7.5, 61, 0.5); c.spawn() }
  put(); put()                                            // five in all: not four
  var p = dg_player(true)
  dg_use(p)
  ok(f.stage === null && dg_kept(p) && !dg_summoned(p) && dg_crystals().length === 2, 'the respawn does not start: the crystal is kept and the End Crystals placed for it are gone (' + dg_crystals().length + ')')
  dg_away(p)
  dg_clear(); f = dg_fight(true, true); put()
  p = dg_player(true)
  dg_use(p)
  ok(f.stage === 'START' && dg_crystals().length === 4 && !dg_kept(p), 'one End Crystal a player had set there is used as one of the four')
  dg_away(p)
  dg_clear(); dg_fight(false, true)
  new DG_Dragon(DG_END, 0, 80, 0)
  p = dg_player(true)
  dg_use(p)
  ok(dg_kept(p) && dg_told(p, 'already flies'), 'while a dragon lives the crystal is kept')
  dg_away(p)
})

T_run('dragon gate: which spawns are let through', function () {
  var here = T_server.players
  for (var i = 0; i < here.length; i++) dg_away(here[i])
  dg_clear(); dg_fight(false, true)
  var p = T_newPlayer('Stranger', 'minecraft:the_end', 0, 64, 0)
  ok(dg_spawn().cancelled === false, 'a world whose dragon was killed before: a respawn is let through for a player with no flag')
  dg_clear(); dg_fight(false, false)
  ok(dg_spawn().cancelled === true, 'a world whose dragon never died: it is not')
  var saved = new DG_Dragon(DG_END, 0, 80, 0)
  saved.persistentData.putBoolean('icraft_dragon_allowed', true)
  ok(T_fire('E.spawned', { entity: saved, level: DG_END, server: T_server }).cancelled === false, 'a dragon let through once is not deleted when its chunk is loaded again')
  ok(p.persistentData.getBoolean('icraft_end_notified') === true, 'the notice of the exploration was given')
})

T_run('dragon gate: clean', function () {
  ok(T_UNCAUGHT.length === 0, 'no handler threw past its guard: ' + T_UNCAUGHT.join(' / '))
})
