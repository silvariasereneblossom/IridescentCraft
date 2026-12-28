// @file kubejs/startup_scripts/broken_item_inert.js
// @events ForgeEvents.onEvent
// =============================================================================
// A broken item (tag icraft_broken, durability at its pin) is inert: it gives
// no armour, toughness or any other attribute, and it cannot be used on a block.
// =============================================================================
// WHY (master design document, "Items don't break: they go inert": an inert
// item cannot deal damage, provide armor, or mine). kubejs/server_scripts/
// death_penalty.js tags the item and stops mining, direct melee and a right
// click in the air. Until 2026-12-28 nothing else read the tag: a broken
// chestplate protected in full for ever, a broken hoe tilled, a broken flint
// and steel lit (audit 2026-12-28, SC-02 / CB-04).
//
// WHAT THIS DOES
//   1. ItemAttributeModifierEvent (posted by ItemStack.getAttributeModifiers,
//      for every slot, on both sides): a broken stack's modifiers are cleared.
//      A living entity re-reads a worn stack's modifiers when the stack changes
//      (LivingEntity.collectEquipmentChanges: ItemStack.matches fails as soon
//      as the tag or the damage changes), so the armour goes at the tick the
//      sweep tags the piece and comes back at the tick a repair clears the tag.
//   2. PlayerInteractEvent.RightClickBlock: the item's use is denied
//      (setUseItem DENY). The BLOCK is still used: a player holding a broken
//      pickaxe opens a chest or a door as before. KubeJS's BlockEvents
//      .rightClicked could only cancel both.
//
// "Broken" is what death_penalty.js calls genuinely inert (isGenuinelyInert /
// isWornOut there; keep the two in step): the tag, on a damageable item that
// has been used at all, with the damage at max - 1 or beyond. A stale tag on a
// repaired item does nothing here (the server script clears it).
//
// NOT COVERED: modifiers another mod adds in a listener that runs after this
// one (KubeJS registers at NORMAL priority; a mod listening at LOW or LOWEST
// still adds its own, e.g. an affix). The item's own armour and toughness are
// in the event from the start and are always cleared. A Curios slot does not
// post this event. Using a broken item on an entity (shears) is not blocked.
//
// REVERT: delete this file (three trees) and take the options object off
// icraft.death_penalty.broken_weapon; the tag then stops three actions again.
//
// ForgeEvents exists in startup scripts only and registers at the first startup
// load: a change to this file needs a restart, not a /reload.
// =============================================================================

;(function () {
  var BROKEN_TAG = 'icraft_broken'
  var INERT_THRESHOLD = 1     // the same pin as death_penalty.js: max - 1

  // No write and no log in here: this runs for every attribute read of every stack.
  var inert = function (stack) {
    if (stack == null || stack.isEmpty()) return false
    var nbt = stack.nbt
    if (nbt == null || !nbt.getBoolean(BROKEN_TAG)) return false
    if (!stack.isDamageableItem()) return false
    var damage = stack.damageValue
    return damage > 0 && damage >= stack.maxDamage - INERT_THRESHOLD
  }
  // For the offline rig's probe and the engine tests; nothing else uses it.
  global.icraftBrokenInert = inert

  ForgeEvents.onEvent('net.minecraftforge.event.ItemAttributeModifierEvent', icraft.guard('broken_item_inert', 'ForgeEvents.onEvent', function (event) {
    if (!inert(event.getItemStack())) return
    event.clearModifiers()
  }))

  ForgeEvents.onEvent('net.minecraftforge.event.entity.player.PlayerInteractEvent$RightClickBlock', icraft.guard('broken_item_inert#2', 'ForgeEvents.onEvent', function (event) {
    if (event.isCanceled()) return
    if (!inert(event.getItemStack())) return
    event.setUseItem('DENY')
  }))
})()
