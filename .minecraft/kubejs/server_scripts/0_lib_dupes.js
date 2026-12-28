// priority: 850
// @file kubejs/server_scripts/0_lib_dupes.js
// @events BlockEvents.placed, ServerEvents.loaded
// =============================================================================
// icraft.dupes -- what a bonus drop, a craft refund and the relic sink must ask
// before they hand anything out, so that none of them can be run in a circle.
// =============================================================================
// Exported through `global.icraft.dupes` only (no top-level names):
//
//   blocks    dupes.isOre(block)              -> #forge:ores, or an id whose PATH ends in `_ore`
//             dupes.isPlaced(block)           -> this block was put there (this session, see below)
//             dupes.returnsItself(block, player) -> the player's own break hands the block back
//             dupes.popBonus(block, player, times) -> rolls the block's real drops for the held
//                                                tool `times` more and pops them, never the block
//                                                itself; answers how many stacks came out
//   recipes   dupes.craftable(itemId)         -> true | false | null: some live recipe makes it
//             dupes.reversible(itemId)        -> true | false | null: it can be crafted back into
//                                                something it was crafted from
//             (null = the recipes could not be read: a caller then pays NOTHING)
//             dupes.craftableItems()          -> the ids `craftable` says true to, sorted
//
// WHY (audit 2026-12-28, findings A1, A3, F2 loot, A16):
//   * `id.indexOf('ore') >= 0` on the whole id is true for every `twilightforest:`
//     and `industrialforegoing:` block (f-ORE-st, f-ORE-going). Ask isOre.
//   * A bonus drop that IS the broken block (Silk Touch, ancient debris, a storage
//     block) is placed and broken again for ever. popBonus never pays it.
//   * A free copy, or a free ingot, on a recipe that can be undone at the same
//     table (block <-> ingots <-> nuggets) is free metal. Ask reversible.
//   * An item with a recipe is not loot: paying for it mints the currency out of
//     the ingredients. Ask craftable.
//
// PLACED BLOCKS are remembered in memory, the last PLACED_MAX of them, and
// forgotten at a restart; a piston moves a block away from its mark. So the mark
// is the SECOND guard (it stops place-and-break on blocks that drop something else,
// such as glowstone or clay). What closes the loops for good is that the block
// itself is never paid: that needs no memory.
//
// THE RECIPES are read once from the recipe manager, when the server has loaded
// (after /reload: at the first question): which recipes make which item. Ingredients
// are read only for the items somebody asks about, and the answer is kept.
// reversible(X) = a crafting-table recipe makes X out of some Y, and X alone makes
// that Y at a crafting table or a stonecutter. It asks nothing about amounts, so it
// also names pairs that lose material; the price of that is one bonus less.
// =============================================================================

;(function () {
  if (!icraft.lib.need('core', '0_lib_dupes')) return
  global.icraft = global.icraft || {}
  var core = global.icraft.core

  // ---- blocks -----------------------------------------------------------------
  var PLACED_MAX = 20000
  var placedAt = {}        // '<dimension> <x> <y> <z>' -> id of the block that was placed there
  var placedRing = []      // the keys in the order they came, a ring of PLACED_MAX
  var placedNext = 0

  var keyOf = function (block) {
    return String(block.dimension) + ' ' + Number(block.x) + ' ' + Number(block.y) + ' ' + Number(block.z)
  }

  // Everything that places through the block-place event is marked, not only a player: a machine that
  // puts blocks down for a player to break is the same circle.
  BlockEvents.placed(icraft.guard('0_lib_dupes', 'BlockEvents.placed', function (event) {
    var key = keyOf(event.block)
    if (placedAt[key] === undefined) {
      var old = placedRing[placedNext]
      if (old !== undefined) delete placedAt[old]
      placedRing[placedNext] = key
      placedNext = (placedNext + 1) % PLACED_MAX
    }
    placedAt[key] = String(event.block.id)
  }))

  // The mark holds the block's id: another block that came to stand there is not the placed one.
  var isPlaced = function (block) { return placedAt[keyOf(block)] === String(block.id) }

  var isOre = function (block) {
    if (/_ore$/.test(String(block.id).split(':')[1] || '')) return true
    return !!block.hasTag('forge:ores')
  }

  // The ids that count as "the block itself": its registry id, and the item that places it (a crop's
  // seed, the dust of a redstone wire, the torch of a wall torch).
  var ownIds = function (block) {
    var own = {}
    own[String(block.id)] = true
    var item = block.item
    if (item && !item.isEmpty()) own[String(item.id)] = true
    return own
  }

  var returnsItself = function (block, player) {
    var own = ownIds(block)
    var found = false
    var drops = block.getDrops(player, player.mainHandItem)
    if (drops) drops.forEach(function (drop) { if (drop && !drop.isEmpty() && own[String(drop.id)] === true) found = true })
    return found
  }

  var popBonus = function (block, player, times) {
    var own = ownIds(block)
    var popped = 0
    for (var i = 0; i < times; i++) {
      var drops = block.getDrops(player, player.mainHandItem)
      if (!drops) continue
      drops.forEach(function (drop) {
        if (!drop || drop.isEmpty() || own[String(drop.id)] === true) return
        block.popItem(drop)
        popped++
      })
    }
    return popped
  }

  // ---- recipes ----------------------------------------------------------------
  // The type is asked of the CLASS: on a recipe a script's getType() is KubeJS's own and answers the
  // serializer (`minecraft:crafting_shaped`), not the recipe type.
  var CraftingRecipe = Java.loadClass('net.minecraft.world.item.crafting.CraftingRecipe')
  var StonecutterRecipe = Java.loadClass('net.minecraft.world.item.crafting.StonecutterRecipe')

  var makers = null        // item id -> the recipes that make it, of every type
  var makersFailed = false
  var reversibleMemo = {}

  var buildMakers = function () {
    var began = Date.now()
    var server = Utils.server
    var access = server.registryAccess()
    var found = {}
    var read = 0
    var unread = 0
    var firstUnread = ''
    server.recipeManager.getRecipes().forEach(function (recipe) {
      try {
        var result = recipe.getResultItem(access)
        if (!result || result.isEmpty()) return     // decided at craft time (banner copies, tipped arrows)
        var made = String(result.id)
        if (found[made] === undefined) found[made] = []
        found[made].push(recipe)
        read++
      } catch (e) {
        unread++
        if (firstUnread === '') firstUnread = String(e)
      }
    })
    if (read === 0) throw new Error('the recipe manager answered no recipe with a result (' + unread + ' could not be read: ' + firstUnread + ')')
    makers = found
    console.log('[icraft.dupes] ' + read + ' recipes make ' + Object.keys(found).length + ' items, read in ' + (Date.now() - began) + ' ms')
    if (unread > 0) console.warn('[icraft.dupes] ' + unread + ' recipes could not be read and are left out; the first: ' + firstUnread)
  }

  // false when the recipes cannot be read: said once, and not tried again until the next script load
  var ready = function () {
    if (makers === null && !makersFailed) {
      try { buildMakers() } catch (e) {
        makersFailed = true
        console.error('[icraft.dupes] the recipes could not be read; craft bonuses, craft refunds and the relic sink pay nothing until they can: ' + e)
      }
    }
    return makers !== null
  }

  // A recipe's ingredients, one { item id: true } per filled place.
  var ingredientsOf = function (recipe) {
    var out = []
    recipe.getIngredients().forEach(function (ingredient) {
      if (ingredient.isEmpty()) return
      var ids = {}
      ingredient.getItemIds().forEach(function (id) { ids[String(id)] = true })
      out.push(ids)
    })
    return out
  }

  // `item` alone, at a crafting table or a stonecutter, makes `product`
  var turnsInto = function (item, product) {
    return (makers[product] || []).some(function (recipe) {
      if (!(recipe instanceof CraftingRecipe) && !(recipe instanceof StonecutterRecipe)) return false
      var places = ingredientsOf(recipe)
      return places.length > 0 && places.every(function (ids) { return ids[item] === true })
    })
  }

  var findReversible = function (item) {
    var asked = {}
    return (makers[item] || []).some(function (recipe) {
      if (!(recipe instanceof CraftingRecipe)) return false
      return ingredientsOf(recipe).some(function (ids) {
        return Object.keys(ids).some(function (used) {
          if (used === item || asked[used] === true) return false
          asked[used] = true
          return turnsInto(item, used)
        })
      })
    })
  }

  var craftable = function (itemId) { return ready() ? makers[String(itemId)] !== undefined : null }

  var reversible = function (itemId) {
    if (!ready()) return null
    var item = String(itemId)
    if (reversibleMemo[item] === undefined) {
      try { reversibleMemo[item] = findReversible(item) } catch (e) {
        core.warnOnce('0_lib_dupes:reversible', '[icraft.dupes] the recipes of ' + item + ' could not be compared (no bonus for it): ' + e)
        reversibleMemo[item] = null
      }
    }
    return reversibleMemo[item]
  }

  ServerEvents.loaded(icraft.guard('0_lib_dupes', 'ServerEvents.loaded', function (event) { ready() }))

  global.icraft.dupes = {
    isOre: isOre,
    isPlaced: isPlaced,
    returnsItself: returnsItself,
    popBonus: popBonus,
    craftable: craftable,
    craftableItems: function () { return ready() ? Object.keys(makers).sort() : [] },
    reversible: reversible
  }

  // the last statement: this library ran to its end (icraft.lib, 00_icraft_guard.js)
  icraft.lib.announce('dupes')
})()
