package com.iridescentcraft.reforging.enchant;

import net.minecraft.resources.ResourceLocation;
import net.minecraft.world.item.Item;
import net.minecraft.world.item.ItemStack;
import net.minecraft.world.item.enchantment.EnchantmentCategory;
import net.minecraftforge.common.util.Lazy;
import net.minecraftforge.registries.ForgeRegistries;
import se.mickelus.tetra.aspect.ItemAspect;
import se.mickelus.tetra.aspect.TetraEnchantmentHelper;

import java.util.Set;
import java.util.function.Predicate;

/**
 * Custom EnchantmentCategory that accepts the wand/staff "magic weapon" set
 * (wands + staves across ISS, Dan's Magic, Simple Staves, and our own
 * reforged_wand). Membership mirrors the Apoth {@code magic_weapon}
 * LootCategory registered in
 * {@code kubejs/startup_scripts/magic_weapon_category.js}.
 *
 * <p>Why a custom category instead of vanilla {@code WEAPON}:
 * vanilla {@code WEAPON} (used by sharpness etc.) only accepts
 * {@code Items.SWORD} subclasses. Wands and spellbooks extend Item
 * directly. Our magic-weapon enchants need to land on wands + staves
 * across mods (ISS, Ars, Simple Staves, DM), so an explicit membership
 * set is the right abstraction.
 *
 * <p><b>Why a hardcoded ID set, not the {@code #icraft:magic_weapon} tag.</b>
 * The previous implementation gated membership on
 * {@code new ItemStack(item).is(#icraft:magic_weapon)}. The pack's own
 * diagnostic ({@code magic_weapon_category.js}, diag 2026-05-18) found that
 * identical {@code stack.is(#icraft:magic_weapon)} test mis-resolves for
 * ~20 of 26 items — they fall through to NONE/SWORD instead of
 * magic_weapon — which is exactly why the Apoth {@code LootCategory} side
 * was already switched to a hardcoded ID set. The enchant side kept the
 * fragile tag, so magic enchants inconsistently failed to attach to legit
 * wands/staves. This mirrors the proven hardcoded-set workaround so the
 * enchants attach reliably (enchanting table / anvil / {@code /enchant}).
 *
 * <p>EnchantmentCategory in 1.20.1 is a Forge-extension-style enum;
 * to add custom values we use the Forge IEnchantmentCategory helper
 * via the {@code create} factory.
 */
public final class MagicWeaponCategory {

    /**
     * The 26 wand/staff ids that may carry the magic-weapon enchants.
     *
     * <p><b>Single source of truth:</b>
     * {@code .minecraft/kubejs/data/icraft/tags/items/magic_weapon.json}.
     * Regenerate this set from that file (and keep it in lockstep with the
     * matching set in {@code magic_weapon_category.js}) if the roster changes.
     */
    public static final Set<ResourceLocation> MAGIC_WEAPON_IDS = Set.of(
            // Iridescent Reforging Tetra-modular wand
            new ResourceLocation("iridescent_reforging", "reforged_wand"),
            // Dan's Magic T1 element staves
            new ResourceLocation("dna", "ice_staff"),
            new ResourceLocation("dna", "lightning_staff"),
            new ResourceLocation("dna", "magma_staff"),
            new ResourceLocation("dna", "toxic_staff"),
            new ResourceLocation("dna", "tnt_staff"),
            // Iron's Spellbooks named staves (NOT the spellbook curio items)
            new ResourceLocation("irons_spellbooks", "blood_staff"),
            new ResourceLocation("irons_spellbooks", "graybeard_staff"),
            new ResourceLocation("irons_spellbooks", "ice_staff"),
            new ResourceLocation("irons_spellbooks", "pyrium_staff"),
            new ResourceLocation("irons_spellbooks", "staff_of_the_nines"),
            // Simple Staves tier wands
            new ResourceLocation("simple_staves", "woodenwand"),
            new ResourceLocation("simple_staves", "stone_wand"),
            new ResourceLocation("simple_staves", "iron_wand"),
            new ResourceLocation("simple_staves", "gold_wand"),
            new ResourceLocation("simple_staves", "diamond_wand"),
            new ResourceLocation("simple_staves", "netherite_wand"),
            // Simple Staves element wands
            new ResourceLocation("simple_staves", "flame_wand"),
            new ResourceLocation("simple_staves", "wind_essence_wand"),
            new ResourceLocation("simple_staves", "thunder_wand"),
            new ResourceLocation("simple_staves", "venomite_wand"),
            new ResourceLocation("simple_staves", "viritium_wand"),
            new ResourceLocation("simple_staves", "veil_wand"),
            new ResourceLocation("simple_staves", "void_wand"),
            new ResourceLocation("simple_staves", "tenebrium_wand"),
            new ResourceLocation("simple_staves", "explosion_wand")
    );

    /** True if the item is one of the 26 magic-weapon wands/staves. */
    public static boolean isMagicWeapon(Item item) {
        if (item == null) return false;
        ResourceLocation id = ForgeRegistries.ITEMS.getKey(item);
        return id != null && MAGIC_WEAPON_IDS.contains(id);
    }

    /** True if the stack holds a magic-weapon wand/staff. */
    public static boolean isMagicWeapon(ItemStack stack) {
        return stack != null && !stack.isEmpty() && isMagicWeapon(stack.getItem());
    }

    /** Predicate used by the EnchantmentCategory implementation. */
    private static final Predicate<Item> PREDICATE = MagicWeaponCategory::isMagicWeapon;

    /** Lazy because {@link EnchantmentCategory#create} runs through
     *  ASM-injected dispatch and isn't safe before mod-init phase. */
    private static final Lazy<EnchantmentCategory> CATEGORY = Lazy.of(() ->
            EnchantmentCategory.create("ICRAFT_MAGIC_WEAPON", PREDICATE::test));

    public static EnchantmentCategory get() {
        return CATEGORY.get();
    }

    /** The Tetra {@link ItemAspect} key carried by modules that may receive
     *  the magic-weapon enchants at the Tetra workbench: the modular wand's
     *  handle and the Ars tome's front cover (declared in their variant data).
     *  Only for items used from the hand, because the readers of these enchants
     *  look at the hands. Mage armor carried it until 2026-12-28 and took
     *  enchants that then did nothing. */
    public static final String ASPECT_KEY = "icraft_magic_weapon";

    /** The aspect of the Iron's book, which works from its Curios slot. It
     *  takes the three enchants that are read there, listed in the tag
     *  {@code tetra:additions/icraft_spell_book}: Mana Capacity, Mana Flow and
     *  Attunement. */
    public static final String BOOK_ASPECT_KEY = "icraft_spell_book";

    /**
     * Wire the magic-weapon enchants into Tetra's <b>workbench</b> enchant
     * system (the {@code BookEnchantSchematic}), which is wholly separate
     * from the vanilla anvil/table path gated by {@link #get()} /
     * {@code canEnchant}. Tetra's gate
     * ({@code ItemModuleMajor.acceptsEnchantment} ->
     * {@code TetraEnchantmentHelper.isApplicableForAspects}) matches an
     * enchant to a module by <b>category identity</b> against the rules
     * registered for each aspect the module carries. By mapping our
     * {@code icraft_magic_weapon} aspect to {@link #get()}, every enchant
     * whose category is our magic-weapon category becomes applicable on any
     * module that declares the aspect — independent of the item (no
     * {@code canEnchant} call), so it covers the Ars tome, not just the
     * wand. Capacity to actually hold the enchant still comes from the
     * module's {@code magicCapacity} (Tetra's natural per-item cap).
     *
     * <p>Call from common setup AFTER Tetra's init (the mod already orders
     * itself {@code AFTER tetra} and defers via {@code enqueueWork}).
     * Defensive: a Tetra API move degrades to "workbench enchant absent",
     * the anvil/table path still works.
     */
    public static void registerTetraAspect() {
        try {
            ItemAspect aspect = ItemAspect.get(ASPECT_KEY);
            TetraEnchantmentHelper.registerMapping(
                    aspect, get(),
                    "additions/" + ASPECT_KEY,
                    "exclusions/" + ASPECT_KEY);
            TetraEnchantmentHelper.registerMapping(
                    ItemAspect.get(BOOK_ASPECT_KEY), null,  // no category: the tag alone decides
                    "additions/" + BOOK_ASPECT_KEY,
                    "exclusions/" + BOOK_ASPECT_KEY);
        } catch (Throwable t) {
            // Tetra enchant API unavailable/moved — vanilla anvil path is
            // unaffected. Don't crash setup over a cosmetic-ish workbench gate.
        }
    }

    private MagicWeaponCategory() {}
}
