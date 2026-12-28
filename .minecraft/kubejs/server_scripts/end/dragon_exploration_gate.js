// =============================================================================
// DRAGON EXPLORATION GATE — Players must explore The End before fighting Dragon
// File: kubejs/server_scripts/end/dragon_exploration_gate.js
//
// Design: When a player first enters The End, the Dragon fight does NOT start
// immediately. Instead, the dragon is removed on spawn until the player has
// completed End exploration milestones and uses a Dragon Summoning Crystal
// at the End Portal fountain (0,0).
//
// Exploration Requirements (tracked in persistentData):
//   1. Visited the outer End islands (>500 blocks from 0,0)
//   2. Visited an End City (>1000 blocks from 0,0)
//   3. Killed 5 Shulkers
//   4. Killed at least 50 Endermen in The End
//   5. (Implicit) Surviving and navigating The End
//
// Once all 4 milestones are met, the player can craft and use a
// kubejs:dragon_summoning_crystal at the fountain to start the fight.
//
// Dragon Fight Remastered config does NOT have a disable-initial-spawn
// option, so we use EntityEvents.spawned to remove the dragon until ready.
// =============================================================================

// ---- Constants ----
const END_EXPLORE_OUTER = 500     // Blocks from 0,0 for "outer islands"
const END_EXPLORE_CITY = 1000     // Blocks from 0,0 for "End City vicinity"
const END_ENDERMAN_KILLS = 50     // Required Enderman kills in The End
const END_SHULKER_KILLS = 5       // Required Shulker kills in The End
const DRAGON_SUMMON_RADIUS = 10   // Max distance from 0,0 to use crystal

// =============================================================================
// PREVENT NATURAL DRAGON SPAWN
// Remove the dragon if the player hasn't earned the fight yet.
// Only blocks the INITIAL spawn — respawned dragons (via End Crystals or
// Dragon Summoning Crystal) are allowed.
//
// WHICH SPAWN IS WHICH (2026-12-28). Once the dragon has been killed in this
// world, every later dragon is a respawn somebody paid for, so it is let
// through whoever is there. Until then only the players' flags were asked: a
// respawn by players who were not at the first kill ran its whole animation,
// shut the exit portal, and the dragon was then cancelled. Nobody could leave.
//
// A dragon that was let through once carries END_GATE_STAMP. This event also
// fires when a saved dragon's chunk is loaded again, and the gate used to
// delete a dragon in mid-fight when only unflagged players were left with it.
// =============================================================================
const END_GATE_STAMP = 'icraft_dragon_allowed'

// The End's own fight object. null: this level has none.
function endGateFight(level) {
  let fight = level.getDragonFight()
  return fight ? fight : null
}

// A flagged player in the End, or a world whose dragon has been killed before.
function endGateOpen(level, endPlayers) {
  for (let p of endPlayers) {
    if (p.persistentData.getBoolean('icraft_dragon_summoned') ||
        p.persistentData.getBoolean('icraft_dragon_killed_once')) return true
  }
  let fight = endGateFight(level)
  return fight !== null && fight.hasPreviouslyKilledDragon() === true
}

// Registry id of an entity. Through 0_lib_core.js when it loaded (the `type`
// property is shadowed on some mod entity classes); getType() is KubeJS's
// id-string accessor either way.
function endGateEntityId(entity) {
  try {
    if (global.icraft && global.icraft.core) return global.icraft.core.entityId(entity)
    return String(entity.getType())
  } catch (e) {
    return ''
  }
}

// One "why is there no dragon" notice per player, ever. Never throws: it runs
// right before the cancel below and must not be able to stop it.
function endGateNotify(endPlayers) {
  try {
    endPlayers.forEach(p => {
      if (!p.persistentData.getBoolean('icraft_end_notified')) {
        p.tell(Text.darkPurple('═══════════════════════════════════════'))
        p.tell(Text.darkPurple('  ◆ THE END: EXPLORATION REQUIRED ◆'))
        p.tell(Text.gray('  The Dragon senses your presence but will not'))
        p.tell(Text.gray('  appear until you have proven yourself.'))
        p.tell(Text.white(''))
        p.tell(Text.white('  Explore The End to unlock the Dragon fight:'))
        p.tell(Text.gray('  ○ Reach the outer End islands (500+ blocks out)'))
        p.tell(Text.gray('  ○ Travel 1000+ blocks out, where End Cities stand'))
        p.tell(Text.gray(`  ○ Slay ${END_SHULKER_KILLS} Shulkers`))
        p.tell(Text.gray(`  ○ Defeat ${END_ENDERMAN_KILLS} Endermen in The End`))
        p.tell(Text.white(''))
        p.tell(Text.gray('  Then craft a §5Dragon Summoning Crystal§7, hold it'))
        p.tell(Text.gray('  and sneak at the End Portal fountain (0,0).'))
        p.tell(Text.darkPurple('═══════════════════════════════════════'))
        p.persistentData.putBoolean('icraft_end_notified', true)
      }
    })
  } catch (e) {}
}

// The dragon fight retries the spawn about once a minute for as long as a
// player stands in the arena, so the "blocked" line is logged once per load.
var endGateBlockLogged = false

// The spawn and death handlers are registered for their types (2026-10-30, RAM
// audit F2): KubeJS picks them in Java, where each built an id for every entity
// that joined a level or died, to keep one or two types.
EntityEvents.spawned('minecraft:ender_dragon', icraft.guard('end/dragon_exploration_gate', 'EntityEvents.spawned', event => {
  let entity = event.entity

  // Check if ANY player in The End has the exploration flag set
  let server = entity.level.server
  let endPlayers = []
  server.players.forEach(p => {
    if (p.level.dimension.toString() === 'minecraft:the_end') {
      endPlayers.push(p)
    }
  })

  if (endPlayers.length === 0) return
  if (entity.persistentData.getBoolean(END_GATE_STAMP)) return

  if (endGateOpen(entity.level, endPlayers)) {
    entity.persistentData.putBoolean(END_GATE_STAMP, true)
  } else {
    // Remove the dragon — exploration not complete.
    // Notice and log FIRST: cancel() leaves the handler by throwing, so the
    // code that used to follow it (this notice) never ran -- until 2026-10-10
    // the dragon was silently missing and nobody was told why.
    endGateNotify(endPlayers)
    if (!endGateBlockLogged) {
      endGateBlockLogged = true
      console.log('[IridescentCraft] Dragon spawn blocked — no player in The End has summoned it yet (logged once per load)')
    }
    event.cancel()
  }
}))

// =============================================================================
// END EXPLORATION TRACKING
// Runs every 10 seconds for players in The End
// =============================================================================

global.tick_endExplorationTracking = (event) => {
  let player = event.player
  let dim = player.level.dimension.toString()
  if (dim !== 'minecraft:the_end') return

  let pdata = player.persistentData

  // Skip if already fully explored
  if (pdata.getBoolean('icraft_end_explored')) return

  // Initialize exploration data on first End entry
  if (!pdata.contains('icraft_end_enderman_kills')) {
    pdata.putInt('icraft_end_enderman_kills', 0)
    pdata.putBoolean('icraft_end_outer', false)
    pdata.putBoolean('icraft_end_city', false)
    pdata.putBoolean('icraft_end_shulker', false)
  }

  // Track distance from 0,0 (X/Z only)
  let distSq = player.x * player.x + player.z * player.z

  // Milestone: Outer islands (500+ blocks from 0,0)
  if (!pdata.getBoolean('icraft_end_outer') && distSq >= END_EXPLORE_OUTER * END_EXPLORE_OUTER) {
    pdata.putBoolean('icraft_end_outer', true)
    player.tell(Text.lightPurple('  ◆ End Exploration: Outer Islands reached!'))
    player.server.runCommandSilent(
      `playsound minecraft:block.end_portal.spawn player ${player.username} ~ ~ ~ 0.5`
    )
    checkEndExploration(player)
  }

  // Milestone: End City territory (1000+ blocks from 0,0; distance only, no structure check)
  if (!pdata.getBoolean('icraft_end_city') && distSq >= END_EXPLORE_CITY * END_EXPLORE_CITY) {
    pdata.putBoolean('icraft_end_city', true)
    player.tell(Text.lightPurple('  ◆ End Exploration: End City territory reached (1000 blocks out)!'))
    player.server.runCommandSilent(
      `playsound minecraft:block.end_portal.spawn player ${player.username} ~ ~ ~ 0.5`
    )
    checkEndExploration(player)
  }
}
global.registerPlayerTick('tick_endExplorationTracking', 200, 100)

// =============================================================================
// KILL TRACKING IN THE END
// =============================================================================

var endGateKillTracking = function (event) {
  let entity = event.entity
  let source = event.source
  if (!source || !source.player) return

  let player = source.player
  if (player.level.dimension.toString() !== 'minecraft:the_end') return

  let pdata = player.persistentData
  if (pdata.getBoolean('icraft_end_explored')) return

  let entityId = endGateEntityId(entity)

  // Shulker kills (need 5)
  if (entityId === 'minecraft:shulker') {
    let shulkerKills = pdata.getInt('icraft_end_shulker_kills') + 1
    pdata.putInt('icraft_end_shulker_kills', shulkerKills)

    if (shulkerKills === END_SHULKER_KILLS) {
      pdata.putBoolean('icraft_end_shulker', true)
      player.tell(Text.lightPurple(`  ◆ End Exploration: ${END_SHULKER_KILLS} Shulkers slain!`))
      player.server.runCommandSilent(
        `playsound minecraft:block.end_portal.spawn player ${player.username} ~ ~ ~ 0.5`
      )
      checkEndExploration(player)
    } else if (shulkerKills < END_SHULKER_KILLS) {
      player.tell(Text.gray(`  End Shulkers: ${shulkerKills}/${END_SHULKER_KILLS}`))
    }
  }

  // Enderman kills
  if (entityId === 'minecraft:enderman') {
    let kills = pdata.getInt('icraft_end_enderman_kills') + 1
    pdata.putInt('icraft_end_enderman_kills', kills)

    if (kills === END_ENDERMAN_KILLS) {
      player.tell(Text.lightPurple(`  ◆ End Exploration: ${END_ENDERMAN_KILLS} Endermen defeated!`))
      player.server.runCommandSilent(
        `playsound minecraft:block.end_portal.spawn player ${player.username} ~ ~ ~ 0.5`
      )
      checkEndExploration(player)
    } else if (kills % 5 === 0 && kills < END_ENDERMAN_KILLS) {
      player.tell(Text.gray(`  End Endermen: ${kills}/${END_ENDERMAN_KILLS}`))
    }
  }
}
EntityEvents.death('minecraft:shulker', icraft.guard('end/dragon_exploration_gate', 'EntityEvents.death', endGateKillTracking))
EntityEvents.death('minecraft:enderman', icraft.guard('end/dragon_exploration_gate#3', 'EntityEvents.death', endGateKillTracking))

// =============================================================================
// CHECK IF ALL EXPLORATION MILESTONES MET
// =============================================================================

function checkEndExploration(player) {
  let pdata = player.persistentData
  let outer = pdata.getBoolean('icraft_end_outer')
  let city = pdata.getBoolean('icraft_end_city')
  let shulker = pdata.getBoolean('icraft_end_shulker')
  let endermen = pdata.getInt('icraft_end_enderman_kills') >= END_ENDERMAN_KILLS

  if (outer && city && shulker && endermen) {
    pdata.putBoolean('icraft_end_explored', true)

    player.tell(Text.gold('═══════════════════════════════════════'))
    player.tell(Text.gold('  ★ END EXPLORATION COMPLETE ★'))
    player.tell(Text.white('  You have proven yourself worthy.'))
    player.tell(Text.gray('  Craft a §5Dragon Summoning Crystal§7, hold it in'))
    player.tell(Text.gray('  your main hand and sneak at the End Portal'))
    player.tell(Text.gray('  fountain (0,0) to summon the Ender Dragon!'))
    player.tell(Text.gold('═══════════════════════════════════════'))

    player.server.runCommandSilent(
      `playsound minecraft:ui.toast.challenge_complete player ${player.username}`
    )

    console.log(`[IridescentCraft] ${player.username} completed End exploration`)
  } else {
    // Progress report
    let done = (outer ? 1 : 0) + (city ? 1 : 0) + (shulker ? 1 : 0) + (endermen ? 1 : 0)
    player.tell(Text.gray(`  End Exploration: ${done}/4 milestones complete`))
  }
}

// =============================================================================
// DRAGON SUMMONING CRYSTAL — USE AT FOUNTAIN
// =============================================================================

// No right-click handler: a server poll every 40 ticks. A player in The End
// who has finished exploration, holds the crystal in the MAIN hand, stands
// within DRAGON_SUMMON_RADIUS of the fountain and is SNEAKING at the poll uses
// it up and starts the fight. The texts say "hold it and sneak" for that reason.
//
// WHAT STARTS THE FIGHT (2026-12-28). Two cases, and the crystal is used up only
// when one of them really happened:
//   * the FIRST dragon of this world is still owed. YUNG's Better End Island
//     plays its opening scene when someone first nears the fountain, and the
//     game then tries to place the dragon about once a minute; the gate above
//     cancels it. The player's flag opens the gate, nothing else is needed.
//   * the dragon is DEAD. Nothing comes by itself: a respawn must be started.
//     EndDragonFight.tryRespawn() does that, and Better End Island takes only
//     four End Crystals 7 blocks from the exit portal's centre, one block above
//     its floor (END_RESPAWN_*). The four this script used to summon stood 3
//     blocks out at y 64, and nothing called tryRespawn: every crystal after
//     the first kill was used up for nothing.
// Refused, and kept in the hand: a dragon is alive, a respawn is already
// running, or the first dragon is already free to come.
const END_RESPAWN_OUT = 7
const END_RESPAWN_UP = 1
const END_RESPAWN_SIDES = [[0, -1], [0, 1], [1, 0], [-1, 0]]
const END_REFUSE_EVERY = 200      // ticks between two refusals told to one player

// Better End Island's respawn scene is running (its own field; the game's is not used)
function endRespawnRunning(fight) {
  return fight['betterendisland$getDragonRespawnStage']() !== null
}

// 'alive' | 'running' | 'dead' | 'owed' (the first dragon, or one that was cancelled)
function endFightState(level, fight) {
  if (level.getDragons().size() > 0) return 'alive'
  if (endRespawnRunning(fight)) return 'running'
  return fight.saveData().dragonKilled() === true ? 'dead' : 'owed'
}

// Put the four crystals where they are looked for and start the respawn.
// true: it is running. false: nothing changed (the crystals placed here are gone again).
function endStartRespawn(level, fight) {
  let where = fight.saveData().exitPortalLocation()
  if (!where.isPresent()) return false
  let portal = where.get()
  let y = portal.getY() + END_RESPAWN_UP
  let placed = []
  for (let side of END_RESPAWN_SIDES) {
    let x = portal.getX() + side[0] * END_RESPAWN_OUT
    let z = portal.getZ() + side[1] * END_RESPAWN_OUT
    let there = 0
    level.getEntitiesWithin(AABB.of(x, y, z, x + 1, y + 1, z + 1)).forEach(e => {
      if (endGateEntityId(e) === 'minecraft:end_crystal') there++
    })
    if (there > 0) continue        // a player's own crystal counts: exactly four are wanted
    let crystal = level.createEntity('minecraft:end_crystal')
    crystal.setPosition(x + 0.5, y, z + 0.5)
    crystal.spawn()
    placed.push(crystal)
  }
  fight.tryRespawn()
  if (endRespawnRunning(fight)) return true
  placed.forEach(c => c.discard())
  return false
}

var endRefuseTold = {}
function endRefuse(player, text) {
  let id = String(player.uuid)
  let now = Number(player.level.time)
  if (endRefuseTold[id] !== undefined && now - endRefuseTold[id] < END_REFUSE_EVERY && now >= endRefuseTold[id]) return
  endRefuseTold[id] = now
  player.tell(Text.lightPurple('  ◆ ' + text))
}

global.tick_dragonSummonCrystal = (event) => {
  event.server.players.forEach(player => {
    if (player.level.dimension.toString() !== 'minecraft:the_end') return

    let held = player.mainHandItem
    if (held.isEmpty() || held.id !== 'kubejs:dragon_summoning_crystal') return

    let distSq = player.x * player.x + player.z * player.z
    if (distSq > DRAGON_SUMMON_RADIUS * DRAGON_SUMMON_RADIUS) return

    if (!player.crouching) return

    let pdata = player.persistentData
    if (!pdata.getBoolean('icraft_end_explored')) {
      endRefuse(player, 'The crystal stays dark. Finish your End exploration first (hold a compass to see what is left).')
      return
    }

    let level = player.level
    let fight = endGateFight(level)
    if (fight === null) return
    let inEnd = []
    level.getPlayers().forEach(p => { inEnd.push(p) })
    let state = endFightState(level, fight)
    if (state === 'alive') {
      endRefuse(player, 'The Ender Dragon already flies. Keep your crystal for the next one.')
      return
    }
    if (state === 'dead') {
      if (!endStartRespawn(level, fight)) {
        endRefuse(player, 'The crystal finds no hold on the fountain. Clear the four pedestals around it and try again.')
        console.warn('[IridescentCraft] Dragon Summoning Crystal: the respawn did not start (' + player.username + '); the crystal was kept')
        return
      }
    } else if (endGateOpen(level, inEnd)) {
      // running, or owed with the gate open: a dragon comes without this crystal
      endRefuse(player, 'The Ender Dragon is already on its way. Keep your crystal, and be ready.')
      return
    }

    held.shrink(1)
    pdata.putBoolean('icraft_dragon_summoned', true)

    player.tell(Text.gold('═══════════════════════════════════════'))
    player.tell(Text.gold('  ★ THE DRAGON AWAKENS ★'))
    player.tell(Text.white('  The End shudders as ancient power stirs...'))
    player.tell(Text.gray('  Prepare yourself for the fight!'))
    player.tell(Text.gold('═══════════════════════════════════════'))

    player.server.tell(
      Text.yellow(`★ ${player.username} has summoned the Ender Dragon!`)
    )

    player.server.runCommandSilent(
      `playsound minecraft:entity.ender_dragon.growl player ${player.username} 0 64 0 2 0.5`
    )
    player.server.runCommandSilent(
      `playsound minecraft:block.end_portal.spawn player ${player.username} 0 64 0 2 0.8`
    )

    console.log(`[IridescentCraft] ${player.username} summoned the Ender Dragon!`)
  })
}
global.registerServerTick('tick_dragonSummonCrystal', 40, 10)

// =============================================================================
// POST-DRAGON: Mark dragon as killed for future spawns
// =============================================================================

EntityEvents.death('minecraft:ender_dragon', icraft.guard('end/dragon_exploration_gate#2', 'EntityEvents.death', event => {
  let entity = event.entity

  // Mark ALL players in The End as having killed the dragon at least once
  entity.level.server.players.forEach(p => {
    if (p.level.dimension.toString() === 'minecraft:the_end') {
      p.persistentData.putBoolean('icraft_dragon_killed_once', true)
      p.persistentData.putBoolean('icraft_dragon_summoned', true)
      // Later respawns pass the gate for everyone (endGateOpen asks the fight itself)
    }
  })
}))

// =============================================================================
// RECIPE: Dragon Summoning Crystal
// =============================================================================

ServerEvents.recipes(icraft.guard('end/dragon_exploration_gate', 'ServerEvents.recipes', event => {
  // Dragon Summoning Crystal: 4x Ender Pearl + 2x End Crystal + 1x Nether Star.
  //
  // 2026-10-10: this used to need 2x kubejs:reality_progression_token_t4 as
  // well. That legacy token has had no source since the token currency was
  // retired (2026-06-01), and the End Crystal recipe was removed outright in
  // recipes/tier_gated_recipes.js, so the crystal -- the ONLY way to start the
  // dragon fight (see the spawn block above) -- could not be crafted at all.
  // The tier gate is now the player's stage: this recipe and the restored
  // vanilla End Crystal recipe are both locked to tier_4 in
  // gates/astages_restrictions.js (STAGE-GATED RECIPES).
  event.shaped('kubejs:dragon_summoning_crystal', [
    'PCP',
    ' N ',
    'PCP'
  ], {
    P: 'minecraft:ender_pearl',
    C: 'minecraft:end_crystal',
    N: 'minecraft:nether_star'
  }).id('icraft:dragon_summoning_crystal')
}))

// =============================================================================
// EXPLORATION PROGRESS COMMAND (check via /trigger or chat)
// Show current progress to the player
// =============================================================================

// Use a simple tick check — when a player holds a compass in The End,
// show exploration progress
PlayerEvents.inventoryChanged(icraft.guard('end/dragon_exploration_gate', 'PlayerEvents.inventoryChanged', event => {
  if (event.item.id !== 'minecraft:compass') return
  let player = event.player
  if (player.level.dimension.toString() !== 'minecraft:the_end') return

  let pdata = player.persistentData
  if (pdata.getBoolean('icraft_end_explored')) {
    player.tell(Text.lightPurple('  ◆ End Exploration: COMPLETE. Hold a Dragon Summoning Crystal and sneak at the fountain (0,0)!'))
    return
  }

  let outer = pdata.getBoolean('icraft_end_outer')
  let city = pdata.getBoolean('icraft_end_city')
  let shulker = pdata.getBoolean('icraft_end_shulker')
  let kills = pdata.getInt('icraft_end_enderman_kills')
  let endermen = kills >= END_ENDERMAN_KILLS

  player.tell(Text.darkPurple('  ◆ End Exploration Progress:'))
  player.tell(Text.gray(`    ${outer ? '§a✓' : '§c○'} §7Outer Islands (500+ blocks from center)`))
  player.tell(Text.gray(`    ${city ? '§a✓' : '§c○'} §7End City Territory (1000+ blocks from center)`))
  let shulkerKills = pdata.getInt('icraft_end_shulker_kills')
  player.tell(Text.gray(`    ${shulker ? '§a✓' : '§c○'} §7Slay Shulkers (${Math.min(shulkerKills, END_SHULKER_KILLS)}/${END_SHULKER_KILLS})`))
  player.tell(Text.gray(`    ${endermen ? '§a✓' : '§c○'} §7Defeat Endermen (${Math.min(kills, END_ENDERMAN_KILLS)}/${END_ENDERMAN_KILLS})`))
}))

console.log('[IridescentCraft] Dragon exploration gate loaded')
console.log('  - Dragon blocked until End exploration complete')
console.log('  - 4 milestones: outer islands, End City, 5 Shulkers, 50 Endermen')
console.log('  - Dragon Summoning Crystal required to start fight')
