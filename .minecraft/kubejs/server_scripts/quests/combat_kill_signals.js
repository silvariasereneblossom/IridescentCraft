// =============================================================================
// kubejs/server_scripts/quests/combat_kill_signals.js
//
// Bridges Apotheosis boss + champion kills to the Combat Heracles quests
// (com_apotheosis_boss / com_champion). Heracles has no "kill an affixed mob"
// task type (the mob is an ordinary entity carrying Apotheosis data, not a
// distinct entity type), so the kill is detected here and turned into a
// `heracles:dummy` task plus a persistent flag. heracles_reconcile.js reads
// the flag and force-completes the quest if the dummy arrived while the quest
// was still locked (Heracles drops a dummy for a quest whose dependencies are
// not complete yet).
//
// WHAT IS DETECTED (both read from the victim's FORGE persistent data, where
// Apotheosis writes them -- `victim.forgePersistentData`; no NBT serialisation):
//   * Apotheosis boss      `apoth.boss` = 1b          (ApothBoss.initBoss)
//   * Apotheosis champion  `apoth.miniboss` present   (BossEvents.minibosses writes the
//                          miniboss id, ApothMiniboss then replaces it with 1b)
//     "Champion" is the quest's name for Apotheosis' elite tier, which the mod
//     itself calls a miniboss (Undead Knight, Honeyed Archer, Withering
//     Archer, ...): tougher versions of common mobs, one step below a boss.
//     The Champions mod the old `champion` tag came from is not installed.
//
// 2026-10-10 -- why neither quest ever completed:
//   * the check was `victim.nbt.getString('apoth.boss') === 'true'`: a root-level
//     string. Apotheosis writes a BOOLEAN into the Forge persistent data (saved
//     under ForgeData), so it never matched.
//   * nothing in the pack writes a `champion` tag.
//   * the command was `heracles dummy <id> <player>`. The dummy command takes
//     no player argument (it acts on the command source), so it did not parse.
//     It is now `execute as <player> run heracles dummy <id>`.
//
// WHO: every player the kill counts for (core.bossKillers: within 64 blocks when it
// dies, and the player or the owner of the summon that struck the blow). Until
// 2026-12-28 the player of the killing blow alone.
//
// COST: the victim's two marks are read FIRST (two lookups in a compound that is
// already in memory); players are looked up for an Apotheosis boss or champion only.
//
// RELOAD-SAFE: one EntityEvents.death listener; no item reg / Forge bus.
// Whole file is one IIFE: server scripts share a single Rhino scope.
// =============================================================================

;(function () {
  var FLAG_BOSS = 'icraft_killed_apoth_boss'
  var FLAG_CHAMPION = 'icraft_killed_champion'

  var warned = false

  var fireDummy = function (killer, dummyId) {
    killer.server.runCommandSilent('execute as ' + killer.username + ' run heracles dummy ' + dummyId)
  }

  // each signal is one-shot per character
  var signal = function (player, flag, dummyId) {
    if (player.persistentData.getBoolean(flag)) return
    player.persistentData.putBoolean(flag, true)
    fireDummy(player, dummyId)
  }

  EntityEvents.death(icraft.guard('quests/combat_kill_signals', 'EntityEvents.death', function (event) {
    try {
      var victim = event.entity
      if (!victim) return
      // the victim's two marks first: nearly every death ends here (see COST)
      var forgeData = victim.forgePersistentData
      if (!forgeData) return
      var isBossKill = forgeData.getBoolean('apoth.boss')
      var isChampionKill = forgeData.contains('apoth.miniboss')
      if (!isBossKill && !isChampionKill) return

      var killers = global.icraft.core.bossKillers(victim, event.source)
      for (var i = 0; i < killers.length; i++) {
        if (isBossKill) signal(killers[i], FLAG_BOSS, 'killed_apoth_boss')
        if (isChampionKill) signal(killers[i], FLAG_CHAMPION, 'killed_champion')
      }
    } catch (err) {
      // This fires on every kill: log a failure once, not once per kill.
      if (!warned) {
        warned = true
        console.warn('[combat_kill_signals] death handler threw (logging once): ' + err)
      }
    }
  }))

  console.log('[combat_kill_signals] loaded — Apotheosis boss (apoth.boss) + champion (apoth.miniboss) kill -> Heracles dummy bridges')
})()
