// =============================================================================
// KILL CREDIT -- the systems that pay a boss kill to players, each through its own
// death handler: the exploration tokens, the first-kill rewards, the Apotheosis quest
// signals, the Witch of Ink's counter and the dragon's advancements (2026-12-28,
// audit finding SP-07). The boss rush has its own suite (boss_rush.js); WHO is
// credited is core.bossKillers, pinned in core_helpers.js.
//
// The scene is the same each time: Aster stands beside the boss, Birch 60 blocks away,
// Cedar 200 blocks away with a summon at the boss. Until 2026-12-28 each handler asked
// `source.player`: a kill by Aster paid Aster alone, a kill by Cedar's summon nobody.
// =============================================================================
var KC_Summon = __host.loadClass('mk.W$MagicSummon')
var kc_x = 0
var kc_scene = function () {
  kc_x += 2000
  var at = function (name, d) { return T_newPlayer(name + kc_x, 'minecraft:overworld', kc_x + d, 64, 0) }
  var s = { a: at('Aster', 0), b: at('Birch', 60), c: at('Cedar', 200) }
  s.summon = new KC_Summon('irons_spellbooks:summoned_zombie', T_OW, kc_x, 64, 0)
  s.summon.setSummoner(s.c)
  s.all = [s.a, s.b, s.c]
  s.mob = function (type) { return T_mob(type, 'minecraft:overworld', kc_x, 64, 0) }
  s.dies = function (mob, by) { T_fire('E.death', { entity: mob, source: new MSource('minecraft:mob_attack', by, by), level: T_OW, server: T_server }) }
  return s
}
var kc_tokens = function (p) {
  var g = T.get(p, 'given'), out = []
  for (var i = 0; i < Number(T.size(g)); i++) out.push(Number(A.count(g.get(i))) + 't' + String(g.get(i).id).slice(-1))
  return out.join('+') || '0'
}
var kc_row = function (s, fn) { return s.all.map(fn).join('/') }
var kc_flag = function (key) { return function (p) { return p.persistentData.getBoolean(key) ? 1 : 0 } }
var kc_dropped = function (id) {
  // by uuid: the mock lists an entity when it is built and again when it is added to the level
  var seen = {}, es = T.get(T_OW, 'entities')
  for (var i = 0; i < Number(T.size(es)); i++) { var e = es.get(i); if (e.item && String(e.item.id) === id) seen[String(e.uuid)] = 1 }
  return Object.keys(seen).length
}

T_run('kill credit: loads', function () {
  ok(T_LOAD_ERRORS.length === 0, 'the five scripts load: ' + T_LOAD_ERRORS.join(' / '))
})

T_run('kill credit: exploration tokens', function () {
  var s = kc_scene()
  s.dies(s.mob('minecraft:wither'), s.a)
  ok(kc_row(s, kc_tokens) === '20t3/20t3/0', 'a tier-3 boss, first kill: 20 tier-3 tokens for the killer and for the friend near it (' + kc_row(s, kc_tokens) + ')')
  s.dies(s.mob('minecraft:wither'), s.summon)
  ok(kc_row(s, kc_tokens) === '20t3+12t3/20t3+12t3/20t3', 'the second falls to Cedar\'s summon: the repeat value for two, the first-kill bonus for Cedar (' + kc_row(s, kc_tokens) + ')')
  var m = kc_scene()
  m.dies(m.mob('cataclysm:amethyst_crab'), null)
  ok(kc_row(m, kc_tokens) === '6t3/6t3/0', 'a miniboss that dies to no player pays those near it (' + kc_row(m, kc_tokens) + ')')
  var z = kc_scene()
  z.dies(z.mob('minecraft:zombie'), z.a)
  ok(kc_row(z, kc_tokens) === '0/0/0', 'a zombie pays nobody')
})

T_run('kill credit: Lucifer is paid once', function () {
  var s = kc_scene()
  s.dies(s.mob('cardinal_sins:luciferphase_1'), s.a)
  ok(kc_row(s, kc_tokens) === '0/0/0', 'the first phase, whose death summons him, pays nothing (' + kc_row(s, kc_tokens) + ')')
  s.dies(s.mob('cardinal_sins:lucifer'), s.a)
  ok(kc_tokens(s.a).split('+').length === 1 && kc_tokens(s.a) !== '0', 'Lucifer himself pays, one time (' + kc_tokens(s.a) + ')')
})

T_run('kill credit: first-kill rewards', function () {
  T_rand(0.999)
  var s = kc_scene(), book = 'irons_spellbooks:necronomicon_spell_book', flag = kc_flag('icraft_fk2_dead_king')
  s.dies(s.mob('irons_spellbooks:dead_king'), s.a)
  ok(kc_dropped(book) === 2 && kc_row(s, flag) === '1/1/0', 'two players at their first Dead King: two books, two flags (' + kc_dropped(book) + ', ' + kc_row(s, flag) + ')')
  s.dies(s.mob('irons_spellbooks:dead_king'), s.summon)
  ok(kc_dropped(book) === 3 && kc_row(s, flag) === '1/1/1', 'the next one falls to Cedar\'s summon: one book more, for Cedar (' + kc_dropped(book) + ')')
  var relic = 'simplyswords:dormant_relic', w = kc_scene(), before
  w.dies(w.mob('minecraft:wither'), w.a)
  before = kc_dropped(relic)
  T_rand(0.0)
  w.dies(w.mob('minecraft:wither'), w.a)
  ok(kc_dropped(relic) === before + 1, 'two veterans at a Wither: the 15 % repeat chance is rolled once a kill, not once a veteran (' + (kc_dropped(relic) - before) + ')')
  T_rand(0.999)
  w.dies(w.mob('minecraft:wither'), w.a)
  ok(kc_dropped(relic) === before + 1, 'and a missed roll drops nothing')
})

T_run('kill credit: Apotheosis quest signals', function () {
  var s = kc_scene(), mob = s.mob('minecraft:zombie')
  mob.forgePersistentData.putBoolean('apoth.boss', true)
  A.clearCommands(T_server)
  s.dies(mob, s.a)
  ok(kc_row(s, kc_flag('icraft_killed_apoth_boss')) === '1/1/0', 'both near players get the boss signal')
  var said = String(A.commands(T_server))
  ok(said.indexOf('execute as ' + s.a.username + ' run heracles dummy killed_apoth_boss') >= 0 && said.indexOf('execute as ' + s.b.username + ' run heracles dummy killed_apoth_boss') >= 0, 'each as their own Heracles command')
  ok(kc_row(s, kc_flag('icraft_killed_champion')) === '0/0/0', 'and no champion signal')
})

T_run('kill credit: the Witch of Ink', function () {
  var s = kc_scene(), ink = function (p) { return Number(p.persistentData.getInt('icraft_witch_ink_counter')) }
  KC_WITCHES = [String(s.b.username), String(s.c.username)]
  s.dies(s.mob('minecraft:wither'), s.a)
  ok(kc_row(s, ink) === '0/10/0', 'a named boss killed by a friend: +10 for the Witch 60 blocks away, nothing for who is no Witch (' + kc_row(s, ink) + ')')
  s.dies(s.mob('minecraft:wither'), s.summon)
  ok(kc_row(s, ink) === '0/20/10', 'her own summon strikes: +10 for the Witch 200 blocks away too (' + kc_row(s, ink) + ')')
  var lesser = s.mob('minecraft:zombie')
  lesser.forgePersistentData.putBoolean('apoth.boss', true)
  s.dies(lesser, s.b)
  ok(kc_row(s, ink) === '0/21/10', 'an Apotheosis boss is +1 for the killer alone (' + kc_row(s, ink) + ')')
})

T_run('kill credit: the dragon\'s advancements', function () {
  var end = 'minecraft:the_end'
  var p = T_newPlayer('Slayer', end, 0, 64, 0), q = T_newPlayer('Archer', end, 900, 64, 0), home = T_newPlayer('Homebody', 'minecraft:overworld', 0, 64, 0)
  T_newPlayer('Watcher', end, 5, 64, 0).t_spectate()
  A.clearCommands(T_server)
  T_fire('E.death', { entity: T_mob('minecraft:ender_dragon', end, 0, 80, 0), source: new MSource('minecraft:player_attack', p, p), level: T_level(end), server: T_server })
  var said = String(A.commands(T_server)), got = function (n) { return said.indexOf('advancement grant ' + n + ' only minecraft:end/kill_dragon') >= 0 }
  ok(got('Slayer') && got('Archer'), 'every player in the End at the kill gets minecraft:end/kill_dragon, however far from the dragon')
  ok(!got('Homebody') && !got('Watcher'), 'a player in the Overworld and a spectator do not')
})

T_run('kill credit: clean', function () {
  ok(T_UNCAUGHT.length === 0, 'no handler threw past its guard: ' + T_UNCAUGHT.join(' / '))
  var bad = T_LOG.error.concat(T_LOG.warn).filter(function (l) { return /threw|FAILED|bossKillers/.test(l) })
  ok(bad.length === 0, 'no handler reported a failure: ' + bad.join(' / '))
})
