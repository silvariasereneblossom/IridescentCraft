// Suite affixes, before the scripts load.
global.registerServerTick = function () {}      // 0_tick_master.js; the suite calls global.tick_affixEffects itself
T.clearHurtRegistry()

// SCRIPT-SIDE STAND-IN (not held to the engine by mock-honesty; read with javap from irons_spellbooks 3.15.5.1):
//   io.redspace.ironsspellbooks.capabilities.magic.SummonManager   static setOwner(Entity, Entity),
//                                                                  static setDuration(Entity, int)
var AFX_SUMMONS = []
var AFX_loadClass = Java.loadClass
Java.loadClass = function (name) {
  if (String(name) !== 'io.redspace.ironsspellbooks.capabilities.magic.SummonManager') return AFX_loadClass(name)
  return {
    setOwner: function (summon, owner) {
      AFX_SUMMONS.push('owner ' + summon.type + ' ' + owner.username + ' in world ' + T.get(summon.level, 'entities').contains(summon))
    },
    setDuration: function (summon, ticks) { AFX_SUMMONS.push('duration ' + ticks) }
  }
}
