package com.iridescentcraft.relics.broker;

import com.iridescentcraft.relics.IridescentRelics;
import javax.annotation.Nullable;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.network.chat.Component;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.sounds.SoundEvent;
import net.minecraft.sounds.SoundEvents;
import net.minecraft.world.SimpleMenuProvider;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.inventory.MerchantMenu;
import net.minecraft.world.item.ItemStack;
import net.minecraft.world.item.trading.Merchant;
import net.minecraft.world.item.trading.MerchantOffer;
import net.minecraft.world.item.trading.MerchantOffers;
import net.minecraftforge.registries.ForgeRegistries;

/**
 * A standalone (non-entity) {@link Merchant} backing the Relic Broker Stand's trade GUI.
 *
 * <p>The catalog itself ({@link MerchantOffers}) is built in KubeJS (data/script per the
 * design guardrail — astages tier-gating, buy-relics via {@code relicEssenceValue}, B2
 * rotation/caps) and passed in; this class only supplies the vanilla {@code MerchantMenu}
 * the minimum it needs to render and run trades. It is deliberately NOT a villager entity,
 * so it sidesteps MCA's {@code overwriteOriginalVillagers} replacement.
 *
 * <p>{@link #openTradingScreen} opens a {@link RelicBrokerMenu} instead of the plain
 * {@code MerchantMenu}, whose shift-click needs an entity merchant (see there).
 * {@link #notifyTrade} increments the offer's use count (vanilla relies on the merchant, not
 * the menu slot, to do this — so stock/{@code maxUses} limits work), writes the purchase into
 * the player's stock for the day and counts it against the daily cap.
 */
public class RelicBrokerMerchant implements Merchant {

    @Nullable
    private Player tradingPlayer;
    private MerchantOffers offers;
    /** B2 daily purchase cap (~10/day); 0 = uncapped. The count lives in the player's
     *  persistentData under {@link RelicBroker#TRADES_KEY}; KubeJS resets it on a new world
     *  day (at open), this class only increments + locks. */
    private final int dailyCap;

    public RelicBrokerMerchant(MerchantOffers offers, int dailyCap) {
        this.offers = (offers != null) ? offers : new MerchantOffers();
        this.dailyCap = Math.max(0, dailyCap);
    }

    /** Selling a relic to the Broker (the result is essence): an uncapped sink, so it neither
     *  counts against the daily cap nor is locked by it, and its stock is not remembered. */
    static boolean isBuyback(MerchantOffer offer) {
        return offer.getResult().is(IridescentRelics.RELIC_ESSENCE.get());
    }

    /** One row of the catalog, by what it sells: item, count and NBT (the enchantment of a book). */
    static String offerKey(MerchantOffer offer) {
        ItemStack result = offer.getResult();
        CompoundTag tag = result.getTag();
        return ForgeRegistries.ITEMS.getKey(result.getItem()) + "*" + result.getCount()
                + ((tag != null) ? tag.toString() : "");
    }

    /** Mark every purchase out of stock (greys them out); the relic buy-back stays open.
     *  Vanilla MerchantOffer has no public setter, so increment uses to maxUses. */
    void lockPurchases() {
        for (MerchantOffer offer : this.offers) {
            if (isBuyback(offer)) {
                continue;
            }
            while (!offer.isOutOfStock()) {
                offer.increaseUses();
            }
        }
    }

    /** Take what the player already bought today off the stock of freshly built offers. */
    void applyBoughtToday(CompoundTag bought) {
        for (MerchantOffer offer : this.offers) {
            if (isBuyback(offer)) {
                continue;
            }
            int uses = bought.getInt(offerKey(offer));
            for (int i = 0; i < uses && !offer.isOutOfStock(); i++) {
                offer.increaseUses();
            }
        }
    }

    @Override
    public void openTradingScreen(Player player, Component title, int level) {
        var opened = player.openMenu(new SimpleMenuProvider(
                (id, inventory, who) -> new RelicBrokerMenu(id, inventory, this), title));
        if (opened.isPresent() && !this.offers.isEmpty()) {
            player.sendMerchantOffers(opened.getAsInt(), this.offers, level,
                    this.getVillagerXp(), this.showProgressBar(), this.canRestock());
        }
    }

    @Override
    public void setTradingPlayer(@Nullable Player player) {
        this.tradingPlayer = player;
    }

    @Override
    @Nullable
    public Player getTradingPlayer() {
        return this.tradingPlayer;
    }

    @Override
    public MerchantOffers getOffers() {
        return this.offers;
    }

    @Override
    public void overrideOffers(MerchantOffers newOffers) {
        this.offers = (newOffers != null) ? newOffers : new MerchantOffers();
    }

    @Override
    public void notifyTrade(MerchantOffer offer) {
        // Vanilla AbstractVillager increments uses here (NOT in the result slot), which is
        // what makes maxUses / out-of-stock work. Mirror that.
        offer.increaseUses();

        // Selling relics BACK to the Broker is an uncapped sink: nothing to count.
        if (this.tradingPlayer == null || isBuyback(offer)) {
            return;
        }
        // The row's stock for the day: the offers are rebuilt at every opening, so what was
        // bought has to be remembered with the player (beginDay clears it at dawn).
        CompoundTag bought = RelicBroker.boughtToday(this.tradingPlayer);
        String key = offerKey(offer);
        bought.putInt(key, bought.getInt(key) + 1);

        // B2 ~10/day cap: count this trade in the player's persisted data; at the cap, lock every
        // purchase (so the player can't buy more today) and tell them once.
        if (this.dailyCap > 0) {
            // RelicBroker.data = PlayerPersisted: the count must survive death (see there).
            var data = RelicBroker.data(this.tradingPlayer);
            int count = data.getInt(RelicBroker.TRADES_KEY) + 1;
            data.putInt(RelicBroker.TRADES_KEY, count);
            if (count >= this.dailyCap) {
                lockPurchases();
                // The open screen holds its own copy of the offers: without this it goes on
                // showing the locked rows as available.
                if (this.tradingPlayer instanceof ServerPlayer serverPlayer
                        && serverPlayer.containerMenu instanceof MerchantMenu menu) {
                    serverPlayer.sendMerchantOffers(menu.containerId, this.offers, 1,
                            this.getVillagerXp(), this.showProgressBar(), this.canRestock());
                }
                this.tradingPlayer.displayClientMessage(Component.literal(
                        "§e[Relic Broker]§7 You've used all " + this.dailyCap
                                + " of today's purchases. The Broker restocks at dawn; it still buys relics."), false);
            }
        }
    }

    @Override
    public void notifyTradeUpdated(ItemStack stack) {
        // no-op: no demand/level progression for the Broker
    }

    @Override
    public int getVillagerXp() {
        return 0;
    }

    @Override
    public void overrideXp(int xp) {
        // no-op: the Broker has no villager XP / level progression
    }

    @Override
    public boolean showProgressBar() {
        return false;
    }

    @Override
    public SoundEvent getNotifyTradeSound() {
        return SoundEvents.VILLAGER_YES;
    }

    @Override
    public boolean isClientSide() {
        return this.tradingPlayer != null && this.tradingPlayer.level().isClientSide();
    }
}
