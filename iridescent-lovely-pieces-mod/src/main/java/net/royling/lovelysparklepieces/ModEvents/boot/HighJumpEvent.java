package net.royling.lovelysparklepieces.ModEvents.boot;

import net.minecraft.world.entity.player.Player;
import net.minecraft.world.item.Item;
import net.minecraft.world.phys.Vec3;
import net.minecraftforge.event.entity.living.LivingEvent;
import net.minecraftforge.event.entity.living.LivingFallEvent;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.royling.lovelysparklepieces.ModItem.ModCurios.ModCurios;

import java.util.Set;

/**
 * IRIDESCENT: the higher jump of Foxfoot Boots, Gale Leap Boots and Celestial Beast Shoes.
 *
 * Upstream adds 0.3 to 1.21's player attribute generic.jump_strength. On 1.20.1 that constant is
 * horse.jump_strength, which a player does not have, and a modifier on a missing attribute is
 * skipped without a word: the boots gave no jump at all. Same amount here, on the jump itself.
 */
public class HighJumpEvent {
    private static final double BONUS = 0.3D;

    private static boolean hasHighJumpBoots(Player player){
        Set<Item> worn = ModCurios.wornThisTick(player);
        return worn.contains(ModCurios.FOX_BOOT.get())
                || worn.contains(ModCurios.WIND_LEAP_BOOTS.get())
                || worn.contains(ModCurios.SKY_BEAST_SHOES.get());
    }

    // Runs on both sides, as the jump does: the client moves the player, the server follows.
    @SubscribeEvent
    public static void onJump(LivingEvent.LivingJumpEvent event){
        if(event.getEntity() instanceof Player player && hasHighJumpBoots(player)){
            Vec3 motion = player.getDeltaMovement();
            player.setDeltaMovement(motion.x, motion.y + BONUS, motion.z);
        }
    }

    // The jump is 3.3 blocks high and vanilla forgives 3: without this, every jump on level ground
    // costs half a heart. Jump Boost forgives one block a level for the same reason.
    @SubscribeEvent
    public static void onFall(LivingFallEvent event){
        if(event.getEntity() instanceof Player player && hasHighJumpBoots(player)){
            event.setDistance(Math.max(0F, event.getDistance() - 1F));
        }
    }
}
