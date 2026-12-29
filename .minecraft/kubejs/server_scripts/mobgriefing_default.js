// =============================================================================
// MOBGRIEFING DEFAULT FALSE -- one-shot world initialization
// =============================================================================
// 2026-04-26 user directive: 'mobgriefing false should be a default config'.
//
// Vanilla world creation defaults mobGriefing=true. We override on first
// world load to false. Player can manually re-enable via /gamerule
// mobGriefing true; we don't fight that -- the override is gated by a
// persistent flag so it only fires once per world.
//
// What mobGriefing=false stops (read from the Forge 47.4.6 classes and the mod
// jars, 2026-12-29), for every mob that is not on the allow list below:
//   - a creeper's, ghast's or Wither's explosion breaks no block (it still
//     hurts entities), and a mob's fireball lights no fire
//   - the Wither and the Ender Dragon break no blocks by touching them
//   - endermen neither pick up nor place blocks; silverfish do not enter or
//     leave stone; ravagers do not smash leaves or crops
//   - a mob does not pick items up: no zombie in a dead player's armor, no
//     villager taking food, no allay, no piglin gold
//   - the plain game's farmer task does not run, rabbits and foxes leave crops and
//     berries alone, sheep leave the grass block, snow golems leave no snow,
//     evokers do not recolor sheep, falling mobs do not trample farmland
//
// What it does NOT stop:
//   - village farmers: Townstead gives MCA villagers its own harvest and replant
//     task, which never asks the rule
//   - sheep growing their wool back (EatBlockGoal calls ate() outside the check)
//   - arena damage by the Cataclysm bosses whose config ignores the rule
//     (config/cataclysm-common.toml, ignore_mobgriefing = true)
//
// THE ALLOW LIST: startup_scripts/mob_griefing_allow_list.js lets the entity
// types of the tag #icraft:mob_griefing_allowed act as if the rule were true:
// minecraft:villager, allays, snow golems, foxes, piglins and sheep. MCA's own
// villager types are left off. Ruled by the operator 2026-12-28 / 29.
//
// Trade-off the user accepted: cleaner bases at the cost of some
// emergent gameplay (e.g., creeper-as-mining-tool patterns). Most
// players want this.
//
// Memory: feedback_rhino_scoping.md (var X = function() {} inside try blocks).
// =============================================================================

try {
  var GameRules_mg = Java.loadClass('net.minecraft.world.level.GameRules')

  ServerEvents.loaded(icraft.guard('mobgriefing_default', 'ServerEvents.loaded', function(event) {
    try {
      var server = event.server
      var ow = server.overworld()
      if (!ow) return

      // One-shot guard
      var pdata = null
      try { pdata = ow.getPersistentData ? ow.getPersistentData() : null } catch (_) {}
      if (pdata && pdata.contains('icraft_mobgriefing_default_set')) {
        // Already initialized -- respect any subsequent manual /gamerule changes
        return
      }

      var rules = server.getGameRules()
      var rule = rules.getRule(GameRules_mg.RULE_MOBGRIEFING)
      var current = rule.get()
      if (current) {
        rule.set(false, server)
        console.log('[mobgriefing_default] set mobGriefing=false (was true) on first world load')
      } else {
        console.log('[mobgriefing_default] mobGriefing already false; no change')
      }

      try {
        if (pdata) pdata.putBoolean('icraft_mobgriefing_default_set', true)
      } catch (_) {}
    } catch (e) {
      console.warn('[mobgriefing_default] handler threw: ' + e)
    }
  }))

  console.log('[IridescentCraft] mobgriefing_default loaded -- one-shot mobGriefing=false on world init')
} catch (e) {
  console.warn('[IridescentCraft] mobgriefing_default bootstrap FAILED: ' + e)
}
