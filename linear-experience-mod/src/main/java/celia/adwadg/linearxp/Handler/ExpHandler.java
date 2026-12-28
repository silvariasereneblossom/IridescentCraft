package celia.adwadg.linearxp.Handler;

import celia.adwadg.linearxp.Config.ExpConfig;
import celia.adwadg.linearxp.ExperienceManager;
import celia.adwadg.linearxp.LinearXp;
import celia.adwadg.linearxp.Utils.ExperienceCalculator;
import celia.adwadg.linearxp.Utils.ExpUtils;
import net.minecraftforge.event.entity.player.PlayerXpEvent;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.minecraftforge.fml.common.Mod;

@Mod.EventBusSubscriber(modid = LinearXp.MODID, bus = Mod.EventBusSubscriber.Bus.FORGE)
public class ExpHandler {

    @SubscribeEvent
    public static void onXpChange(PlayerXpEvent.XpChange event) {
        if(ExpConfig.ISENABLE.get()){
            var player = event.getEntity();
            var level = player.experienceLevel;
            int originalAmount = event.getAmount();

            if (originalAmount <= 0) return;

            // IridescentCraft patch: a grant is converted level by level; one big orb used to
            // be credited whole at the rate of the level it was picked up at.
            long accuratedAmount = ExperienceCalculator.creditAccurated(
                    originalAmount, level, ExpUtils.getAccuratedExpValue(player));

            // 增加精确经验值
            ExpUtils.addAccuratedExp(player, accuratedAmount);

            // 获取增加后的精确经验值和实际经验值
            long currentAccurated = ExpUtils.getAccuratedExpValue(player);
            int actualExp = ExpUtils.getActualExp(player);

            ExpDisplayHandler.updatePlayerExpBar(event.getEntity());

            // IridescentCraft patch (#91): vanilla only resyncs XP to the client when
            // ServerPlayer.totalExperience changes (lastSentExp dirty-check in tick()).
            // This mod routes gains through the capability and zeroes the vanilla
            // amount, so totalExperience never moved and the client bar stayed
            // FROZEN forever ("XP is not being collected"). Mirror the intercepted
            // amount into totalExperience: keeps the vanilla total-earned stat
            // meaningful AND trips the resync packet on every pickup.
            player.totalExperience += originalAmount;

            LinearXp.LOGGER.debug("增加后 - 精确经验: {}, 实际经验: {}",
                    currentAccurated, actualExp);

            // 阻止原版经验系统处理这个事件
            event.setAmount(0);
        }
    }
}
