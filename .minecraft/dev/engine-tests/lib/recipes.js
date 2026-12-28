// The recipe manager as 0_lib_dupes.js reads it (after lib/prelude_world.js): `Utils.server`, and recipes a suite
// adds with T_recipe. Script-side stand-ins: the classes behind them (RecipeManager, Recipe, Ingredient) are not in
// truth/engine-members.json. The calls (getRecipes, getType, getResultItem, getIngredients, getItemIds, isEmpty)
// were checked with javap and run against a real recipe manager on a Forge server on 2026-12-28.
var T_RECIPES = []
var T_recipesBroken = false          // true: the recipe manager throws, as after a failed reload
var Utils = {
  server: {
    registryAccess: function () { return 'registry access' },
    recipeManager: { getRecipes: function () { if (T_recipesBroken) throw new Error('mock: no recipes'); return T_RECIPES } }
  }
}
T_honestKeys('Utils', Utils, 'dev.latvian.mods.kubejs.bindings.UtilsWrapper', true)
T_honestKeys('Utils.server', Utils.server, 'net.minecraft.server.MinecraftServer', false)
// The classes the library tells a recipe's type by. A script's getType() on a recipe is KubeJS's (the serializer id):
// seen on the engine, 2026-12-28; the first version of the library read it as the recipe type and found nothing.
var T_CraftingRecipe = function () {}, T_StonecutterRecipe = function () {}, T_OtherRecipe = function () {}
var T_recipeLoadClass = Java.loadClass
Java.loadClass = function (name) {
  if (String(name) === 'net.minecraft.world.item.crafting.CraftingRecipe') return T_CraftingRecipe
  if (String(name) === 'net.minecraft.world.item.crafting.StonecutterRecipe') return T_StonecutterRecipe
  return T_recipeLoadClass(name)
}
// T_recipe('minecraft:crafting_shaped', 'minecraft:stick', [['minecraft:oak_planks', ...], ...]): the serializer id, the result, one list of ids per place ([] = an empty place)
var T_recipe = function (serializer, result, places) {
  var recipe = serializer.indexOf('minecraft:crafting') === 0 ? new T_CraftingRecipe() : serializer === 'minecraft:stonecutting' ? new T_StonecutterRecipe() : new T_OtherRecipe()
  recipe.getType = function () { return serializer }
  recipe.getResultItem = function (access) { if (access !== 'registry access') throw new Error('mock: no registry access'); return new MStack(result, 1) }
  recipe.getIngredients = function () {
    return places.map(function (ids) { return { isEmpty: function () { return ids.length === 0 }, getItemIds: function () { return ids } } })
  }
  T_RECIPES.push(recipe)
}
T_recipe('minecraft:crafting_shaped', 'minecraft:stick', [['minecraft:oak_planks'], ['minecraft:oak_planks']])
