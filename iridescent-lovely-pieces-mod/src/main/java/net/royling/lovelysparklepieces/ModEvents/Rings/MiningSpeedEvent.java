package net.royling.lovelysparklepieces.ModEvents.Rings;

import net.minecraftforge.event.entity.player.PlayerEvent;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.royling.lovelysparklepieces.ModItem.ModCurios.ModCurios;

/**
 * IRIDESCENT: Stonecrusher Ring, "Increases your mining speed". Upstream puts 0.15 on 1.21's
 * player.block_break_speed; the back-port had put it on the attack speed (1.20.1 has no such attribute).
 */
public class MiningSpeedEvent {
    private static final float BONUS = 0.15F;

    @SubscribeEvent
    public static void onBreakSpeed(PlayerEvent.BreakSpeed event){
        if(ModCurios.wornThisTick(event.getEntity()).contains(ModCurios.CRUSH_STONE_RING.get())){
            event.setNewSpeed(event.getNewSpeed() * (1F + BONUS));
        }
    }
}
