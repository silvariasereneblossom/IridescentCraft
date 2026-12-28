package com.iridescentcraft.relics.broker;

import net.minecraft.world.entity.player.Inventory;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.inventory.MerchantMenu;
import net.minecraft.world.inventory.Slot;
import net.minecraft.world.item.ItemStack;

/**
 * The Broker's server-side trade menu: a vanilla {@link MerchantMenu} (same menu type, so the
 * client opens its own vanilla screen) whose shift-click on the result works with a merchant
 * that is not an entity.
 *
 * <p>Vanilla {@code MerchantMenu.quickMoveStack} moves the result into the inventory, then plays
 * the trade sound by casting the merchant to {@code Entity}. {@link RelicBrokerMerchant} is not
 * one, so the cast threw AFTER the goods had moved and BEFORE {@code Slot.onTake} took the
 * payment, counted the trade and the daily cap; the server swallows an exception of a click
 * packet, and closing the window handed the payment back (audit 2026-12-28, REL-1: free goods).
 * Answering {@code true} from {@code Merchant.isClientSide} would skip the cast, but then
 * {@code MerchantMenu.removed} no longer returns what lies in the payment slots.
 */
public class RelicBrokerMenu extends MerchantMenu {

    private static final int RESULT_SLOT = 2;
    private static final int INVENTORY_START = 3;
    private static final int INVENTORY_END = 39;

    public RelicBrokerMenu(int containerId, Inventory inventory, RelicBrokerMerchant merchant) {
        super(containerId, inventory, merchant);
    }

    @Override
    public ItemStack quickMoveStack(Player player, int index) {
        if (index != RESULT_SLOT) {
            return super.quickMoveStack(player, index);
        }
        Slot slot = this.slots.get(index);
        if (!slot.hasItem()) {
            return ItemStack.EMPTY;
        }
        // The vanilla result branch, without the entity-only sound.
        ItemStack moving = slot.getItem();
        ItemStack before = moving.copy();
        if (!this.moveItemStackTo(moving, INVENTORY_START, INVENTORY_END, true)) {
            return ItemStack.EMPTY;
        }
        slot.onQuickCraft(moving, before);
        if (!moving.isEmpty()) {
            // Only part of it fitted (a relic pays up to 500 essence). The payment is taken
            // whole, and the slot is about to be refilled: drop the rest at the player's feet.
            player.drop(moving.copy(), false);
            moving.setCount(0);
        }
        slot.setByPlayer(ItemStack.EMPTY);
        slot.onTake(player, moving);
        return before;
    }
}
