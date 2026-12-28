package com.iridescentcraft.reforging.replacement;

import com.iridescentcraft.modspells.item.ModularArsSpellBookItem;
import com.iridescentcraft.modspells.item.ModularSpellBookItem;
import com.iridescentcraft.modspells.item.SpellbookConversion;
import com.iridescentcraft.reforging.IridescentReforging;
import com.iridescentcraft.reforging.item.ItemModularArmor;
import com.iridescentcraft.reforging.item.ItemModularWand;
import com.iridescentcraft.reforging.item.SkinNbt;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.ListTag;
import net.minecraft.resources.ResourceLocation;
import net.minecraft.world.entity.EquipmentSlot;
import net.minecraft.world.entity.ai.attributes.Attribute;
import net.minecraft.world.entity.ai.attributes.AttributeModifier;
import net.minecraft.world.entity.ai.attributes.Attributes;
import net.minecraft.world.item.ArmorItem;
import net.minecraft.world.item.ItemStack;
import net.minecraftforge.registries.ForgeRegistries;
import se.mickelus.tetra.module.ItemUpgradeRegistry;

import java.util.Map;
import java.util.Set;
import java.util.function.BiFunction;

/**
 * Replacement hook registered with Tetra's ItemUpgradeRegistry.
 *
 * Tetra fires hooks AFTER applying a vanilla replacement (item-class swap
 * + default modules). Signature: (original, replaced) -> finalStack.
 *
 * Tetra builds the new stack from the replacement's own item stack: of the
 * original it keeps the damage value and the enchantments, nothing else. This
 * hook adds, for every item of ours (armor, wand, both spell books):
 *   - the rest of the original's NBT: Apotheosis affixes, gems and rarity,
 *     custom name, armor trim, inscribed spells (operator's ruling
 *     2026-12-28: a conversion keeps what the player paid for; before it,
 *     only armor with a specialized_replacements entry kept them)
 *   - full durability
 *
 * and only for armor whose source has a specialized_replacements entry
 * (e.g., Cultist Hood):
 *   - tag.Skin = the entry's skin_id
 *   - the source item's own attribute modifiers and durability baseline
 */
public final class SpecializedReplacementHook {

    public static void register() {
        if (ItemUpgradeRegistry.instance == null) {
            IridescentReforging.LOGGER.warn(
                    "[SpecializedReplacementHook] ItemUpgradeRegistry not initialized yet -- hook NOT registered");
            return;
        }
        ItemUpgradeRegistry.instance.registerReplacementHook(HOOK);
        IridescentReforging.LOGGER.info(
                "[SpecializedReplacementHook] registered Tetra replacement hook");
    }

    private static final BiFunction<ItemStack, ItemStack, ItemStack> HOOK = (original, replaced) -> {
        // Only act if the result is one of our reforged items.
        if (replaced == null || replaced.isEmpty() || !isOurs(replaced)) return replaced;
        keepSourceNbt(original, replaced);
        if (replaced.getItem() instanceof ModularSpellBookItem) {
            SpellbookConversion.keepSpellSlots(original, replaced);
        }
        if (!(replaced.getItem() instanceof ItemModularArmor)) return replaced;

        // Look up specialized replacement enrichment for the original's item.
        var sourceId = ForgeRegistries.ITEMS.getKey(original.getItem());
        if (sourceId == null) return replaced;
        var defOpt = SpecializedReplacementRegistry.get().getForSourceItem(sourceId);
        if (defOpt.isEmpty()) return replaced;
        var def = defOpt.get();
        IridescentReforging.LOGGER.debug(
                "[SpecializedReplacementHook] DIAG enriching {} -> skin {}", sourceId, def.skinId());

        // Set skin tag — drives attribute aggregation, renderer dispatch,
        // set bonuses, display name.
        CompoundTag tag = replaced.getOrCreateTag();
        tag.putString(SkinNbt.SKIN_NBT_KEY, def.skinId());

        // 2026-05-21: Capture mod-specific attribute modifiers from the
        // source item BEFORE the swap loses them. ISS armor (Wizard
        // Leggings, Wandering Mage Robes, Cultist Hood, etc.) stores its
        // mana / spell_power / cooldown bonuses in the item class's
        // getDefaultAttributeModifiers(slot) override, NOT in NBT. The
        // earlier "copy missing NBT keys" pass can't preserve those
        // because they were never in NBT. Result: tester report 2026-05-21
        // "Wizard Leggings -> Tetra modular replacement lost a notable
        // amount of mana."
        //
        // Strategy: read original.getAttributeModifiers(slot) (which
        // returns the merged Item+NBT view), filter out vanilla minecraft:*
        // attributes (Tetra modular armor adds those itself via modules),
        // serialize the mod-specific ones to NBT under icraft_inherited_
        // modifiers. InheritedAttributeHandler reads this at runtime via
        // ItemAttributeModifierEvent and layers the modifiers onto the
        // reforged stack.
        if (original.getItem() instanceof ArmorItem armorOriginal) {
            EquipmentSlot armorSlot = armorOriginal.getEquipmentSlot();
            var sourceMods = original.getAttributeModifiers(armorSlot);
            ListTag inheritedList = new ListTag();
            // Track vanilla baseline values for the specialization-comfort
            // pass below. We accumulate ADDITION operations on
            // minecraft:generic.armor / armor_toughness here, then take 25%
            // (floor) as the baseline. MULTIPLY operations are intentionally
            // ignored -- those scale armor relative to whatever's there,
            // which doesn't translate cleanly to a flat baseline.
            double vanillaArmorAddition = 0.0;
            double vanillaToughnessAddition = 0.0;
            for (Map.Entry<Attribute, AttributeModifier> entry : sourceMods.entries()) {
                Attribute attr = entry.getKey();
                ResourceLocation attrId = ForgeRegistries.ATTRIBUTES.getKey(attr);
                if (attrId == null) continue;
                AttributeModifier mod = entry.getValue();
                if ("minecraft".equals(attrId.getNamespace())) {
                    // Vanilla armor / toughness from source -- feed baseline
                    // accumulators, then SKIP from icraft_inherited_modifiers
                    // (Tetra module aggregation handles vanilla armor).
                    if (mod.getOperation() == AttributeModifier.Operation.ADDITION) {
                        if (attr == Attributes.ARMOR) {
                            vanillaArmorAddition += mod.getAmount();
                        } else if (attr == Attributes.ARMOR_TOUGHNESS) {
                            vanillaToughnessAddition += mod.getAmount();
                        }
                    }
                    continue;
                }
                // Mod-specific stat -- serialize for InheritedAttributeHandler.
                CompoundTag entryTag = new CompoundTag();
                entryTag.putString("attribute", attrId.toString());
                entryTag.putString("slot", armorSlot.getName());
                entryTag.putString("name", mod.getName() == null ? "" : mod.getName());
                entryTag.putUUID("uuid", mod.getId());
                entryTag.putDouble("amount", mod.getAmount());
                entryTag.putString("operation", mod.getOperation().name());
                inheritedList.add(entryTag);
            }
            if (!inheritedList.isEmpty()) {
                tag.put("icraft_inherited_modifiers", inheritedList);
                IridescentReforging.LOGGER.debug(
                        "[SpecializedReplacementHook] inherited {} mod-specific attribute modifier(s) from {}",
                        inheritedList.size(), sourceId);
            }

            // -------------------------------------------------------------
            // Specialization-comfort baselines: carry forward part of the
            // source's durability + armor + toughness so a Tetra-converted
            // unique armor doesn't immediately downgrade the player on raw
            // defense + lifespan. Tetra modules + honing recover the rest.
            //   durability: 50% of source maxDamage, floor (applied here)
            //   armor:      RAW source armor stored; carried weightClass% at
            //               runtime (ROBE 50 / LIGHT 65 / MEDIUM 75 / HEAVY
            //               100) by InheritedAttributeHandler -- a piece built
            //               heavy keeps all its source armor, robe keeps half.
            //   toughness:  RAW source toughness stored; same dynamic carry.
            // -------------------------------------------------------------
            int sourceMaxDamage = original.getMaxDamage();
            if (sourceMaxDamage > 0) {
                int durBaseline = sourceMaxDamage / 2;  // 50% floor via int division
                if (durBaseline > 0) {
                    tag.putInt("icraft_baseline_durability", durBaseline);
                }
            }
            // Store the RAW source armor/toughness; the weight-class fraction
            // is applied dynamically in InheritedAttributeHandler so it tracks
            // whatever major the player builds (replaces the old flat 25%).
            if (vanillaArmorAddition > 0) {
                tag.putDouble("icraft_source_armor", vanillaArmorAddition);
            }
            if (vanillaToughnessAddition > 0) {
                tag.putDouble("icraft_source_toughness", vanillaToughnessAddition);
            }
            IridescentReforging.LOGGER.debug(
                    "[SpecializedReplacementHook] baselines from {}: dura={} srcArmor={} srcToughness={}",
                    sourceId, sourceMaxDamage / 2, vanillaArmorAddition, vanillaToughnessAddition);
        }

        return replaced;
    };

    private static boolean isOurs(ItemStack stack) {
        return stack.getItem() instanceof ItemModularArmor
                || stack.getItem() instanceof ItemModularWand
                || stack.getItem() instanceof ModularSpellBookItem
                || stack.getItem() instanceof ModularArsSpellBookItem;
    }

    /** Keys of the original that would be wrong on the new stack. */
    private static final Set<String> NOT_KEPT = Set.of(
            // Tetra has already copied the source's wear as an absolute number,
            // on a maximum that is often far smaller (200 of 528 -> 200 of 140).
            ItemStack.TAG_DAMAGE,
            // death_penalty.js's mark for a piece at its last point of durability
            "icraft_broken",
            // vanilla reads this list INSTEAD of the item's own modifiers, so a
            // copy would switch off everything the modules give
            "AttributeModifiers",
            SkinNbt.SKIN_NBT_KEY);

    /**
     * Copy every NBT key the new stack does not own yet. Tetra writes its own
     * keys (modules, materials, hone counters, enchantments) before the hook
     * runs, so those win. Generic on purpose: a list of known keys dropped the
     * Iron's Spells stat keys once (2026-05-20).
     */
    private static void keepSourceNbt(ItemStack original, ItemStack replaced) {
        CompoundTag tag = replaced.getOrCreateTag();
        tag.remove(ItemStack.TAG_DAMAGE);  // start at full durability
        CompoundTag source = original.getTag();
        if (source == null) return;
        for (String key : source.getAllKeys()) {
            if (!tag.contains(key) && !NOT_KEPT.contains(key)) {
                tag.put(key, source.get(key).copy());
            }
        }
    }

    private SpecializedReplacementHook() {}
}
