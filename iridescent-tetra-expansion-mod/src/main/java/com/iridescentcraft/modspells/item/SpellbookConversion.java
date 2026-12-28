package com.iridescentcraft.modspells.item;

import io.redspace.ironsspellbooks.api.spells.ISpellContainer;
import net.minecraft.world.item.ItemStack;

/** What a workbench conversion of an Iron's Spells book needs beyond its NBT. */
public final class SpellbookConversion {

    /**
     * The inscribed spells arrive with the source's NBT, and so does its number
     * of slots (5 on a copper book). Give the book its own number back; the
     * spells keep their slots. A source with more slots keeps them all.
     */
    public static void keepSpellSlots(ItemStack original, ItemStack replaced) {
        if (!ISpellContainer.isSpellContainer(original)) return;
        if (!(replaced.getItem() instanceof ModularSpellBookItem book)) return;
        var spells = ISpellContainer.get(original).mutableCopy();
        spells.setMaxSpellCount(Math.max(spells.getMaxSpellCount(), book.getMaxSpellSlots()));
        ISpellContainer.set(replaced, spells.toImmutable());
    }

    private SpellbookConversion() {}
}
