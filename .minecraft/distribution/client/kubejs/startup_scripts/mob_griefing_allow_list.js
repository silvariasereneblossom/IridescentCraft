// @file kubejs/startup_scripts/mob_griefing_allow_list.js
// @events ForgeEvents.onEvent
// @live mob-griefing-allowed
// =============================================================================
// Allays carry items, piglins take gold, foxes eat berries, snow golems leave
// snow and sheep eat grass, although the game rule mobGriefing is false.
// =============================================================================
// Ruled by the operator 2026-12-28 (the six types) and 2026-12-29 (MCA's two
// villager types stay OFF). The game rule stays false
// (server_scripts/mobgriefing_default.js).
//
// THE LIST IS DATA: the entity type tag #icraft:mob_griefing_allowed, file
//   kubejs/data/icraft/tags/entity_types/mob_griefing_allowed.json
// To change who is on it, edit that file (three trees: sync-distros.ps1 -Fix).
// No code changes, and /reload is enough.
//
// VILLAGERS: MCA replaces every minecraft:villager with mca:male_villager or
// mca:female_villager (config/mca.json, overwriteOriginalVillagers), so the
// minecraft:villager line reaches nobody while that is on. Their farmers farm
// all the same: Townstead's HarvestWorkTask never asks the rule. What they do
// not do is pick items up; adding the two MCA ids to the tag would allow that.
//
// THE HOOK (javap, forge-1.20.1-47.4.6)
//   ForgeEventFactory.getMobGriefingEvent(level, entity) posts
//   EntityMobGriefingEvent and reads the game rule only when the result is
//   still DEFAULT. ALLOW here is "as if the rule were true" for that entity.
//   Only a DEFAULT result is changed: Open Parties and Claims answers DENY on
//   the same event for a mob it keeps out of a claim, and that must stand in
//   whichever order the two listeners run.
//
// COST: Mob.aiStep asks this every tick for every mob that can pick up loot.
//   One tag test per call: Holder.is(tag) is one Set.contains on the set the
//   game itself builds when tags load. No list, no string and no log in here.
//
// NOT COVERED: code that reads the game rule itself and never posts the event
//   (vanilla PitcherCropBlock and PowderSnowBlock; the Naturalist bear and
//   vulture, the Alex's Mobs crow, the Ad Astra permafrost grazing goal). A
//   listed mob's PROJECTILE is its own entity type and is not on the list.
//
// ForgeEvents exists in startup scripts only and registers at the first startup
// load: a change to THIS file needs a restart, not a /reload.
// =============================================================================

;(function () {
  var TagKey = Java.loadClass('net.minecraft.tags.TagKey')
  var Registries = Java.loadClass('net.minecraft.core.registries.Registries')
  var ResourceLocation = Java.loadClass('net.minecraft.resources.ResourceLocation')
  var Result = Java.loadClass('net.minecraftforge.eventbus.api.Event$Result')

  var ALLOWED = TagKey.create(Registries.ENTITY_TYPE, new ResourceLocation('icraft', 'mob_griefing_allowed'))
  var ALLOW = Result.ALLOW
  var DEFAULT = Result.DEFAULT
  var said = false

  ForgeEvents.onEvent('net.minecraftforge.event.entity.EntityMobGriefingEvent', icraft.guard('mob_griefing_allow_list', 'ForgeEvents.onEvent', function (event) {
    if (!event.getEntity().getEntityType().is(ALLOWED)) return
    if (event.getResult() !== DEFAULT) return
    event.setResult(ALLOW)
    if (!said) {
      said = true
      icraft.live.fired('mob-griefing-allowed')
    }
  }))
})()
