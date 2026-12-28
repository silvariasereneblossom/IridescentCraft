// =============================================================================
// Broken Item Tooltip — Client Script
// Shows "BROKEN" on an item the durability clamp / death penalty left inert
// (tag icraft_broken; see kubejs/server_scripts/death_penalty.js).
// =============================================================================
// Registered per item id, for every item that has durability. Until 2026-12-28
// it was registered for the four armour-weight tags only, so a broken sword,
// pickaxe, bow or shield showed no line (audit SC-02 / CB-04).
//
// Why per id: addAdvancedToAll was seen to do nothing in KubeJS
// 2001.6.5-build.16 (armor_weight_tooltip.js, dna_simple_staves_tooltip.js),
// and the per-id / per-tag path is the one those scripts proved. If the item
// list cannot be read, the four armour tags are registered as before and the
// client log says so.
//
// IMPORTANT: do NOT use `stack.isEmpty` as a guard — bare property access
// returns the function reference (always truthy) in this Rhino. Call it, or
// use the `stack.nbt` null-check + `getBoolean('icraft_broken')` as below.
// =============================================================================

const BROKEN_FALLBACK_TAGS = [
  '#icraft:armor_robe',
  '#icraft:armor_light',
  '#icraft:armor_medium',
  '#icraft:armor_heavy'
]

function brokenTooltipHandler(stack, advanced, text) {
  if (!stack.nbt) return
  if (!stack.nbt.getBoolean('icraft_broken')) return
  text.add(1, Text.red(Text.of('✘ BROKEN').bold()))
  text.add(2, Text.gray('Repair it at an anvil to use it again'))
}

ItemEvents.tooltip(icraft.guard('broken_tooltip', 'ItemEvents.tooltip', event => {
  var registered = 0
  try {
    var ids = Item.getTypeList()
    for (var i = 0; i < ids.size(); i++) {
      var id = String(ids.get(i))
      var stack = Item.of(id)
      if (stack.isEmpty() || !stack.isDamageableItem()) continue
      event.addAdvanced(id, brokenTooltipHandler)
      registered++
    }
  } catch (e) {
    console.error('[broken_tooltip] could not walk the item list after ' + registered + ' items (' + e + ')')
  }
  if (registered === 0) {
    console.error('[broken_tooltip] no item with durability was registered: the BROKEN line shows on armour only')
    BROKEN_FALLBACK_TAGS.forEach(tag => {
      event.addAdvanced(tag, brokenTooltipHandler)
    })
  } else {
    console.log('[broken_tooltip] BROKEN line registered for ' + registered + ' items with durability')
  }
}))
